// Text recognition, taken from Pixlift (geragarazagh/pixlift, ocr.swift, itself OCR.app's), where every choice below
// is measured and explained; a fix there is copied here, and the other way round. Kept here: Vision's reading of one
// picture, the cleanup of Vision's typical slips and the self-test with its cache repair. Left out: the screen capture,
// barcodes and Pixlift's further looks (a 1x pass as insurance, tiles for big pictures, other scripts' models word by
// word), which make Copy Text exact to the character at about nine times the work, for words a search finds anyway
// (measured: pictureLines below). Copia's own use: picturetext.swift.
//
// Why it is built this way (macOS 27.0.1, measured):
// - The legacy VNRecognizeTextRequest path stalls and fails on macOS 27 (TRex #92,
//   macshot #439); the Swift RecognizeTextRequest API exists only from macOS 15. So: Swift API
//   from 15, legacy on 13 and 14. Below 13 Vision has no Cyrillic and no language detection.
// - No list of languages anywhere: Vision's automatic detection picks the language line by line,
//   and with it on the language list changes nothing (every language, 4 looks, measured). What
//   Apple adds to Vision works here without a new build.
// - Detection takes one language per line, so a word in another script inside a Latin or Cyrillic
//   line comes out as confident nonsense ("The word low means hello"); Pixlift puts such words right
//   with other models' second looks, which Copia leaves out (whole lines of any script are read).
// - Vision compiles its model per program into ~/Library/Caches/<id>/com.apple.e5rt.e5bundlecache.
//   The first request after that takes ~33 s, and a bad compile can make every later
//   request silently drop whole lines. So the model is checked on a known card (in Copia once per
//   system and app version); on failure the cache is removed and compiled again.
// - .fast recognition has no Cyrillic ("CKa4aki yepe3"), so there is no .fast fallback.
// - usesLanguageCorrection must stay on: off, Russian turns into noise.
// - 1.5x upscaling gave the fewest errors (code braces, small text).

import AppKit
import CoreImage
import Vision

// MARK: recognition

/// A line as Vision read it, whichever API did. Boxes are normalized, origin at the bottom left.
struct Line: @unchecked Sendable {   // boxOf reads Vision's finished answer
    var text: String
    var box: CGRect
    var boxOf: (Range<String.Index>) -> CGRect?
}

let ciContext = CIContext()

func upscaled(_ image: CGImage, _ scale: CGFloat) -> CGImage {
    let f = CIFilter(name: "CILanczosScaleTransform")!
    f.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
    f.setValue(scale, forKey: kCIInputScaleKey)
    let out = f.outputImage!
    return ciContext.createCGImage(out, from: out.extent.integral) ?? image
}

/// The legacy API gets one queue of its own, for the reason below. A request that never comes back would hold it, and with
/// it every request after, until the app is started again: after two minutes (the first one compiles Vision's model, half a
/// minute on a slow Mac) its caller gets an error, the next one a new queue, and only the stuck thread stays behind.
final class VisionQueue: @unchecked Sendable {   // everything below is read and written under `lock`
    static let shared = VisionQueue()
    private let lock = NSLock()
    private let limit: Double
    private var queue = DispatchQueue(label: "vision")
    private var waiting: [(id: Int, run: () -> Void, fail: (Error) -> Void)] = []
    private var current: Int?
    private var last = 0
    init(limit: Double = 120) { self.limit = limit }

    func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            last += 1
            let id = last
            waiting.append((id, { let r = Result { try work() }; if self.ended(id) { c.resume(with: r) } }, { c.resume(throwing: $0) }))
            lock.unlock()
            next()
        }
    }

    private func next() {
        lock.lock(); defer { lock.unlock() }
        guard current == nil, !waiting.isEmpty else { return }
        let job = waiting.removeFirst()
        current = job.id
        queue.async(execute: job.run)
        // Only the id and the failure wait here: the whole job held its picture for the two minutes, 180 MB a screen.
        let id = job.id, fail = job.fail
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
            guard self.ended(id, stuck: true) else { return }
            fail(NSError(domain: "Vision", code: 1, userInfo: [NSLocalizedDescriptionKey: "Vision did not answer"]))
        }
    }

    /// True for whoever comes first, the request's answer or its time limit; the next request then starts.
    private func ended(_ id: Int, stuck: Bool = false) -> Bool {
        lock.lock()
        let first = current == id
        if first {
            current = nil
            if stuck { queue = DispatchQueue(label: "vision") }
        }
        lock.unlock()
        if first { next() }
        return first
    }
}

func onVisionQueue<T>(_ work: @escaping () throws -> T) async throws -> T { try await VisionQueue.shared.run(work) }

/// Vision blocks the thread it runs on. Enough requests at once use up Swift's thread pool, which is as
/// wide as the Mac has cores, and then all of them hang for good: measured on 4 cores on macOS 13 and
/// 15, never seen on 12. So never more than two at a time, on any Mac.
actor Gate {
    // A slow request keeps its slot until it is given up (throughGate), so when nothing has moved for 15 s the first one
    // waiting enters however full it looks: one, and the next only after another 15 s with nothing moving, or when that
    // one leaves. (Each waiting request had 15 s of its own:
    // the dozen tiles of a large picture, queued together, all went in together, the very crowd the gate is against.)
    private let patience: Double
    private var free = 2
    private var waiting: [(id: Int, go: CheckedContinuation<Void, Never>)] = []
    private var last = 0
    private var moved = DispatchTime.now()
    init(patience: Double = 15) { self.patience = patience }
    func enter() async {
        if free > 0 { free -= 1; moved = .now(); return }
        last += 1
        let id = last
        await withCheckedContinuation { c in
            waiting.append((id, c))
            Task { await self.watch(id) }
        }
    }
    // One let in past a full gate takes a slot too, so `free` goes below 0; whoever leaves hands its slot on, and with
    // nobody waiting gives it back, so the gate is two wide again once the line is empty.
    func leave() {
        moved = .now()
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().go.resume() }
    }
    private func watch(_ id: Int) async {
        while waiting.contains(where: { $0.id == id }) {
            let left = patience - Double(DispatchTime.now().uptimeNanoseconds - moved.uptimeNanoseconds) / 1e9
            if left <= 0 {
                free -= 1; moved = .now()
                waiting.removeFirst().go.resume()
            } else {
                try? await Task.sleep(nanoseconds: UInt64(left * 1e9) + 1_000_000)
            }
        }
    }
}
let gate = Gate()

struct VisionStalled: Error {}

/// Seconds a request may take. Long while models compile at launch (30 s and more each), short after.
/// Vision has stalled for good once in about 3 000 requests here, with nothing running: without a
/// limit the app then ignores its hot key until restarted. A stalled request is abandoned.
nonisolated(unsafe) var visionLimit: UInt64 = 300

/// One Vision request through the gate, given up after visionLimit seconds; the time runs from its turn, not from its
/// place in the line, or the last tiles of a large picture ran out of time before they began and their text was missing
/// without a word. One given up gives its slot back then: Vision stalls for good now and then, and two such requests left
/// every later one waiting its 15 s until the app was started again.
func throughGate<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
    await gate.enter()
    let limit = visionLimit
    return try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
        let once = Once()
        Task.detached {
            let r: Result<T, Error>
            do { r = .success(try await work()) } catch { r = .failure(error) }
            if once.first() { await gate.leave(); c.resume(with: r) }
        }
        Task.detached {
            try? await Task.sleep(nanoseconds: limit * 1_000_000_000)
            if once.first() { await gate.leave(); c.resume(throwing: VisionStalled()) }
        }
    }
}


final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; defer { done = true }; return !done }
}

/// `language` nil: Vision detects it, line by line. Otherwise that language's model reads everything.
func read(_ image: CGImage, language: String? = nil) async throws -> [Line] {
    if #available(macOS 15, *) { return try await throughGate { try await readNow(image, language: language) } }
    return try await onVisionQueue {   // a limit of its own (VisionQueue)
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = true
        r.minimumTextHeight = 0
        r.automaticallyDetectsLanguage = language == nil
        if let language { r.recognitionLanguages = [language] }
        try VNImageRequestHandler(cgImage: image).perform([r])
        return (r.results ?? []).compactMap { o in
            guard let t = o.topCandidates(1).first else { return nil }
            return Line(text: t.string, box: o.boundingBox, boxOf: { (try? t.boundingBox(for: $0))?.boundingBox })
        }
    }
}

@available(macOS 15, *)
func readNow(_ image: CGImage, language: String?) async throws -> [Line] {
    var r = RecognizeTextRequest()
    r.recognitionLevel = .accurate
    r.usesLanguageCorrection = true
    r.minimumTextHeightFraction = 0
    r.automaticallyDetectsLanguage = language == nil
    if let language { r.recognitionLanguages = [Locale.Language(identifier: language)] }
    return try await r.perform(on: image).compactMap { o in
        guard let t = o.topCandidates(1).first else { return nil }
        return Line(text: t.string, box: o.boundingBox.cgRect, boxOf: { t.boundingBox(for: $0)?.boundingBox.cgRect })
    }
}

func visionLanguages() -> [String] {
    if #available(macOS 15, *) {
        var r = RecognizeTextRequest()
        r.recognitionLevel = .accurate
        return r.supportedRecognitionLanguages.map(\.maximalIdentifier)
    }
    let r = VNRecognizeTextRequest()
    r.recognitionLevel = .accurate
    return ((try? r.supportedRecognitionLanguages()) ?? []).map { Locale.Language(identifier: $0).maximalIdentifier }
}

/// Vision can fail once while it compiles a model ("Unable to compile network", macOS 15); once more is enough.
func readRetrying(_ image: CGImage) async throws -> [Line] {
    do { return try await read(image) } catch { return try await read(image) }
}

// MARK: cleanup of Vision's typical slips

let latinToCyr: [Character: Character] = ["a": "а", "e": "е", "o": "о", "p": "р", "c": "с", "y": "у", "x": "х", "i": "і",
    "A": "А", "B": "В", "E": "Е", "K": "К", "M": "М", "H": "Н", "O": "О", "P": "Р", "C": "С", "T": "Т", "X": "Х", "I": "І"]
let cyrToLatin: [Character: Character] = Dictionary(latinToCyr.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })

func isCyr(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy { (0x400...0x4FF).contains($0.value) } }
func isLat(_ c: Character) -> Bool { c.isLetter && c.unicodeScalars.allSatisfy { $0.value < 0x250 } }

// A word mixing Latin and Cyrillic letters is an OCR slip: bring lookalikes to the word's main script.
func fixWord(_ w: Substring) -> String {
    let cyr = w.filter(isCyr).count, lat = w.filter(isLat).count
    guard cyr > 0, lat > 0 else { return String(w) }
    let map = cyr >= lat ? latinToCyr : cyrToLatin
    let fixed = String(w.map { map[$0] ?? $0 })
    return (fixed.filter(isCyr).count == 0 || fixed.filter(isLat).count == 0) ? fixed : String(w)
}

// A one-letter Latin word before a Cyrillic one is a Cyrillic word ("request y гілці"). Lowercase
// only: "Vitamin C для" keeps its Latin C. Only letters that are words in Russian or Ukrainian: «x равно 5» keeps its x.
func fixLoneLetters(_ line: String) -> String {
    var words = line.components(separatedBy: " ")
    for i in words.indices.dropLast() where words[i].count == 1 && words[i + 1].first.map(isCyr) == true {
        if let c = words[i].first, "aocyi".contains(c), let cyr = latinToCyr[c] { words[i] = String(cyr) }
    }
    return words.joined(separator: " ")
}

func clean(_ line: String) -> String {
    var out = ""
    var start = line.startIndex
    for i in line.indices where !line[i].isLetter {
        out += fixWord(line[start..<i]); out.append(line[i]); start = line.index(after: i)
    }
    out += fixWord(line[start...])
    out = fixLoneLetters(out)
    if out.contains(where: isCyr) { out = out.replacingOccurrences(of: "Nº", with: "№").replacingOccurrences(of: "N°", with: "№") }
    return out.trimmingCharacters(in: .whitespaces)
}

// MARK: self-test and cache repair

func card(_ text: String, points: CGFloat, canvas: CGSize? = nil) -> CGImage {
    let a = NSAttributedString(string: text, attributes: [.font: NSFont(name: "Helvetica Neue", size: points * 2) ?? NSFont.systemFont(ofSize: points * 2), .foregroundColor: NSColor.black])
    let s = a.boundingRect(with: NSSize(width: 6000, height: 6000), options: [.usesLineFragmentOrigin]).size
    let size = canvas ?? CGSize(width: s.width + 80, height: s.height + 60)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
    a.draw(in: NSRect(x: 40, y: 30, width: s.width + 2, height: s.height + 2))
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage!
}

func distance(_ a: [Character], _ b: [Character]) -> Int {
    if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
    var p = Array(0...b.count)
    for i in 1...a.count {
        var c = [i]
        for j in 1...b.count { c.append(min(p[j] + 1, c[j - 1] + 1, p[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))) }
        p = c
    }
    return p[b.count]
}

// Lines for the self-test, one for each model; a model this system's Vision lacks is left out.
// Four to a card: macOS 27.3 leaves the Korean line out of eight scripts on one card at 13 pt, and reads it with three
// others. That is this Vision and no bad compile, but the app compiled the model three times and warned at every launch
// (2026-12-22; OCR.app's e30af96).
let cardTexts: [String] = {
    let scripts = Set(visionLanguages().compactMap { $0.split(separator: "-").dropFirst().first.map(String.init) })
    let others = [("Jpan", "今日は天気がとても良いので公園を散歩しました。"), ("Kore", "오늘 날씨가 정말 좋아서 공원을 산책했습니다."),
                  ("Thai", "วันนี้อากาศดีมาก เราจึงไปเดินเล่นในสวน"), ("Arab", "الطقس جميل جدا اليوم لذلك ذهبنا إلى الحديقة."),
                  ("Deva", "आज मौसम बहुत अच्छा है इसलिए हम घूमने गए।")]
    return (["Ещё вчера съёмка шла по плану, жёлтый свет.", "Їжак ґречно просив у бджоли ще трохи меду.",
             "The quick brown fox jumps over the lazy dog."] + others.filter { scripts.contains($0.0) }.map(\.1)).chunks(of: 4).map { $0.joined(separator: "\n") }
}()

extension Array {
    func chunks(of n: Int) -> [[Element]] { stride(from: 0, to: count, by: n).map { Array(self[$0..<Swift.min($0 + n, count)]) } }
}

// Returns nil when Vision reads the card right, else a description of what went wrong.
func selfTest() async -> String? {
    // Two ordinary sizes. A card of small text on a whole empty screen was tried too: Vision itself misreads
    // it on macOS 13 and 15 (measured), so it warned at every launch about nothing.
    let cases = [13.0, 20.0].flatMap { points in cardTexts.map { ($0, card($0, points: points)) } }
    for (n, (text, img)) in cases.enumerated() {
        let want = Array(text.replacingOccurrences(of: "\n", with: " "))
        let count = text.split(separator: "\n").count
        do {
            let got = try await pictureLines(img)
            let text = Array(got.joined(separator: " "))
            let errors = distance(want, text)
            if got.count != count || errors > want.count / 20 {
                return "card \(n + 1) (\(img.width)x\(img.height)): \(got.count) of \(count) lines, \(errors) wrong characters\n" + got.joined(separator: "\n")
            }
        } catch {
            return "card \(n + 1): \(error)"
        }
    }
    return nil
}

func modelCache() -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "OCR").appendingPathComponent("com.apple.e5rt.e5bundlecache")
}



// MARK: Copia's reading for the search

/// The largest picture read at 1.5x: a 16-inch MacBook Pro's full screen (3456 px) still is; bigger ones are read at
/// their own size, so the picture in memory stays under ~140 MB.
let upscaleLimit = 6000

/// A picture's lines for the search: one pass at 1.5x (Pixlift's best scale), cleaned. Measured on 20 of his
/// screenshots (2026-12-13, 3456 × 2234 mostly): 98.3 % of the words Pixlift's full Copy Text finds, at 0.72 s of CPU
/// a picture against its 6.41 s; at 1x 96.7 % at 0.57 s (whole lines of small Cyrillic came out in Latin lookalikes);
/// with tiles 99.0 % at 3.36 s.
func pictureLines(_ image: CGImage) async throws -> [String] {
    let scale: CGFloat = max(image.width, image.height) * 3 / 2 <= upscaleLimit ? 1.5 : 1
    return try await readRetrying(scale == 1 ? image : upscaled(image, scale)).map { clean($0.text) }
}

func pictureText(_ image: CGImage) async throws -> String {
    try await pictureLines(image).filter { !$0.isEmpty }.joined(separator: "\n")
}
