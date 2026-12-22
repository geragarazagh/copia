// One row of the list: a picture of what was copied, its text or name, when and how big, and the copying app's icon.
// Picked rows take the person's own selection colour (System Settings: accent and highlight colour), grey when the
// panel does not have the keyboard, as every Mac list does; picked in a set of two or more, they carry their paste
// order as a plain number at the row's end.
import AppKit
import UniformTypeIdentifiers
import QuickLookThumbnailing

final class EntryCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("entry")
    private let thumb = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let appIcon = NSImageView()
    private let number = NSTextField(labelWithString: "")
    private var selected = false, focused = true
    /// Quick Pick's key for this row («⌘3») while its modifier is held: shown where the order number or the app's icon is.
    var shortcut: String?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: panelSize.width, height: rowH))
        identifier = Self.id
        let x0 = listInset + 10
        thumb.frame = NSRect(x: x0, y: (rowH - rowPicture) / 2, width: rowPicture, height: rowPicture)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        appIcon.frame = NSRect(x: panelSize.width - listInset - 12 - 20, y: (rowH - 20) / 2, width: 20, height: 20)
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        // One line each, ending in «…» (0.4 wrapped a text into two lines with a word-wrapping label, and a long word,
        // a link or a key with no spaces, ran out of the panel with no «…»: his recording of a 743-character copy).
        title.lineBreakMode = .byTruncatingTail
        title.cell?.truncatesLastVisibleLine = true
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.isSelectable = false
        meta.font = .systemFont(ofSize: 12)
        meta.lineBreakMode = .byTruncatingTail
        number.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        number.alignment = .right
        number.isHidden = true
        for v in [thumb, title, meta, appIcon, number] as [NSView] { addSubview(v) }
        layoutText()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shownEntry: Entry?
    private weak var shownStore: Store?
    private var thumbWatch: NSObjectProtocol?
    deinit { if let thumbWatch { NotificationCenter.default.removeObserver(thumbWatch) } }

    /// The line that a search found in the entry (picturetext.swift), shown in place of the title.
    private(set) var found: FoundLine?

    func show(_ e: Entry, store: Store, found: FoundLine? = nil) {
        shownEntry = e; shownStore = store
        self.found = found
        thumb.image = Thumbs.shared.thumb(e, store: store, side: rowPicture)
        // A file's Quick Look picture comes later, off the main thread (Thumbs.finderThumbs): the row takes it then.
        if thumbWatch == nil {
            thumbWatch = NotificationCenter.default.addObserver(forName: Thumbs.ready, object: nil, queue: .main) { [weak self] n in
                guard let self, let e = self.shownEntry, let st = self.shownStore, n.userInfo?["id"] as? Int64 == e.id else { return }
                self.thumb.image = Thumbs.shared.thumb(e, store: st, side: rowPicture)
            }
        }
        appIcon.image = Thumbs.shared.app(e.app)
        title.stringValue = shownTitle(e)
        meta.stringValue = metaText(e)
        showFound()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityChildren([])   // its labels hold what must not be read out
        setAccessibilityLabel(spokenTitle(e) + ", " + kindLabel(e) + ", " + (e.concealed ? timeText(e.copied) : meta.stringValue))
    }

    /// VoiceOver's press on a row: picks it, as a click does.
    var press: () -> Void = {}
    override func accessibilityPerformPress() -> Bool { press(); return true }

    private func showFound() {
        guard let found, let font = title.font else { return }
        title.attributedStringValue = foundTitle(found, font: font, color: selected && focused ? .alternateSelectedControlTextColor : .labelColor)
    }

    /// Spotlight's row: the picture, then the name over one grey line of facts, both ending in «…» before the
    /// trailing icon; no space kept for anything else, so the facts follow the time with no gap.
    private func layoutText() {
        let x = listInset + 10 + rowPicture + 10
        let w = appIcon.frame.minX - 10 - x
        let th: CGFloat = 18, mh: CGFloat = 15, gap: CGFloat = 1
        let top = ((rowH - th - gap - mh) / 2).rounded()
        title.frame = NSRect(x: x, y: top, width: w, height: th)
        meta.frame = NSRect(x: x, y: top + th + gap, width: w, height: mh)
        number.frame = NSRect(x: appIcon.frame.maxX - 40, y: (rowH - 18) / 2, width: 40, height: 18)
    }

    func update(selected s: Bool, badge n: Int?, focused f: Bool) {
        selected = s; focused = f
        setAccessibilitySelected(s)
        let strong = s && f
        title.textColor = strong ? .alternateSelectedControlTextColor : .labelColor
        showFound()
        meta.textColor = strong ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
        // The paste order of a set of two or more: a plain number at the row's end, in the row's own text colour, where
        // the copying app's icon sits (his pick 2026-11-14 ~19:05 of four variants; 0.4's accent circles are gone:
        // «Apple has nothing like them»). Typography, as Mail's and Reminders' counts.
        number.stringValue = shortcut ?? n.map(String.init) ?? ""
        number.textColor = strong ? .alternateSelectedControlTextColor : shortcut != nil ? .secondaryLabelColor : .labelColor
        number.isHidden = shortcut == nil && n == nil
        appIcon.isHidden = !number.isHidden
        needsDisplay = true
    }

    override func draw(_ r: NSRect) {
        guard selected else { return }
        (focused ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: listInset, dy: 0), xRadius: 10, yRadius: 10).fill()
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // Tests: what the row shows.
    var titleFrame: NSRect { title.frame }
    var titleText: String { title.stringValue }
    var titleAttributed: NSAttributedString { title.attributedStringValue }
    var numberShown: String? { number.isHidden ? nil : number.stringValue }
}

/// A title as VoiceOver may say it: a password manager's copy is on the screen in clear by design, but not read to a room.
func spokenTitle(_ e: Entry) -> String { e.concealed ? L("Concealed item") : shownTitle(e) }

/// The height of a kind offered by «/».
let kindRowH: CGFloat = 40

/// A kind offered while «/…» is typed: the big window's sidebar symbol and name; the one Return picks in the accent
/// colour, as Spotlight marks the suggestion its Return takes.
final class KindCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("kind")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    var highlighted = false { didSet { tint(); needsDisplay = true } }
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: panelSize.width, height: kindRowH))
        identifier = Self.id
        icon.frame = NSRect(x: listInset + 16, y: (kindRowH - 20) / 2, width: 24, height: 20)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.frame = NSRect(x: listInset + 52, y: (kindRowH - 18) / 2, width: panelSize.width - 2 * listInset - 70, height: 18)
        addSubview(icon); addSubview(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ p: Pane) {
        icon.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        title.stringValue = p.title
        tint()
    }

    private func tint() {
        title.textColor = highlighted ? .alternateSelectedControlTextColor : .labelColor
        icon.contentTintColor = highlighted ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    override func draw(_ r: NSRect) {
        guard highlighted else { return }
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: listInset, dy: 0), xRadius: 10, yRadius: 10).fill()
    }

    var titleText: String { title.stringValue }
    var titleAttributed: NSAttributedString { title.attributedStringValue }
}

/// The kind picked with «/», before the search text: a soft capsule with the kind's symbol and name, as the search
/// tokens of Mail and Finder.
final class KindToken: NSView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        title.font = .systemFont(ofSize: 15, weight: .medium)
        title.textColor = .labelColor
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon); addSubview(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    private(set) var pane: Pane?
    func show(_ p: Pane) {
        pane = p
        icon.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        title.stringValue = p.title
        title.sizeToFit()
        let h: CGFloat = 28
        icon.frame = NSRect(x: 8, y: (h - 16) / 2, width: 18, height: 16)
        title.frame = NSRect(x: 30, y: ((h - title.frame.height) / 2).rounded(), width: title.frame.width, height: title.frame.height)
        setFrameSize(NSSize(width: title.frame.maxX + 9, height: h))
    }
    override var fittingSize: NSSize { frame.size }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor }
}

/// «7:34 · 3456 × 2234 · 6,2 МБ», «7:31 · 1 162 символа», «7:27 · https://…», «7:30 · RGB 10 · 132 · 255».
func metaText(_ e: Entry) -> String {
    var p = [timeText(e.copied)]
    switch e.kind {
    case .text: p.append(counted(e.charCount, "character|characters"))
    case .link:   // the address under the page's title; a bare address is already the title
        if e.title != e.address { p.append(e.address) }
    case .color: if let (r, g, b) = rgb(e.title) { p.append("RGB \(r) · \(g) · \(b)") }
    case .image:
        if e.width > 0 { p.append("\(e.width) × \(e.height)") }   // several: the title already says how many
        p.append(sizeText(e.bytes))
    case .files:   // several files: the title already says how many
        if e.bytes > 0 { p.append(sizeText(e.bytes)) }
    case .other: p.append(sizeText(e.bytes))
    }
    return p.joined(separator: " · ")
}

/// The order badge of the big window's grids (views.swift, badgeView): an accent circle, a white digit, a thin white
/// ring that keeps it readable on an accent picture. From
/// 10 on it grows into a capsule to the right, its left edge and height kept, as Apple's count badges do (on 27.2 a
/// ⌘A of 22 entries drew «22» touching the ring, 2026-11-14).
final class Badge: NSView {
    var number: Int? { didSet { needsDisplay = true; setFrameSize(frame.size) } }
    private func label(_ h: CGFloat) -> NSAttributedString {
        let size = h * 0.58
        var font = NSFont.systemFont(ofSize: size, weight: .bold)
        if let d = font.fontDescriptor.withDesign(.rounded) { font = NSFont(descriptor: d, size: size) ?? font }
        return NSAttributedString(string: number.map(String.init) ?? "", attributes: [.font: font, .foregroundColor: NSColor.white])
    }
    override func setFrameSize(_ s: NSSize) {
        let w = (number ?? 0) < 10 ? s.height : max(s.height, (label(s.height).size().width + s.height * 0.6).rounded(.up))
        super.setFrameSize(NSSize(width: w, height: s.height))
    }
    override func draw(_ r: NSRect) {
        guard number != nil else { return }
        let c = bounds.insetBy(dx: 0.75, dy: 0.75)
        let shape = NSBezierPath(roundedRect: c, xRadius: c.height / 2, yRadius: c.height / 2)
        NSColor.controlAccentColor.setFill()
        shape.fill()
        NSColor.white.setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
        let s = label(bounds.height)
        let z = s.size()
        s.draw(at: NSPoint(x: bounds.midX - z.width / 2, y: bounds.midY - z.height / 2))
    }
}

/// Pictures for the rows, bounded LRU so scrolling thousands of entries never balloons RAM.
final class Thumbs {
    static let shared = Thumbs()
    static let maxCache = 200
    private var cache: [String: NSImage] = [:]
    private var cacheOrder: [String] = []
    private var apps: [String: NSImage] = [:]

    var cacheCount: Int { cache.count }

    private func touch(_ key: String) {
        if let i = cacheOrder.firstIndex(of: key) { cacheOrder.remove(at: i) }
        cacheOrder.append(key)
    }

    private func storeThumb(_ img: NSImage, for key: String) {
        cache[key] = img
        touch(key)
        if cacheOrder.count > Self.maxCache {
            let drop = cacheOrder.count - Self.maxCache
            for k in cacheOrder.prefix(drop) { cache.removeValue(forKey: k) }
            cacheOrder.removeFirst(drop)
        }
    }

    /// The picture of an entry at `side` points (the panel's rows: 40; the big window's icons: up to 128).
    func thumb(_ e: Entry, store: Store, side: CGFloat = 40) -> NSImage {
        let key = "\(e.id)-\(Int(side))-\(e.digest.prefix(16))"   // the digest: edited or copied again, it is another picture
        if let i = cache[key] {
            touch(key)
            if e.kind == .link, e.thumb == nil { SiteIcons.shared.want(e) }   // asked again in an hour, when none came (icons.swift)
            return i
        }
        let i = make(e, store: store, side: side)
        storeThumb(i, for: key)
        if e.kind == .files { finderThumbs(e, store: store, key: key, side: side) }
        return i
    }

    /// A file copied in Finder gets Finder's own picture of it wherever it is shown, by the system's means only
    /// (finderpictures.swift: Quick Look's thumbnail in icon mode, the file's icon until it comes and for a file the
    /// system has no picture of). His word 2026-12-08: no blank page where macOS can show the file; 2026-12-09: every
    /// file exactly as Finder shows it, image files too. Several files: the first three, each its own picture.
    private func finderThumbs(_ e: Entry, store: Store, key: String, side: CGFloat) {
        let paths = Array(filePaths(e, store: store).prefix(e.count == 1 ? 1 : 3))
        for p in paths where FinderPictures.shared.cached(p, side: side) == nil {
            FinderPictures.shared.request(p, side: side) { [weak self, weak store] _ in
                guard let self, let store else { return }
                self.storeThumb(self.make(e, store: store, side: side), for: key)
                NotificationCenter.default.post(name: Thumbs.ready, object: nil, userInfo: ["id": e.id])
            }
        }
    }

    static let ready = Notification.Name("CopiaThumbReady")

    /// An entry changed (edited, reverted): its pictures are made again.
    func forget(_ id: Int64) {
        let prefix = "\(id)-"
        for k in cache.keys where k.hasPrefix(prefix) { cache[k] = nil }
        cacheOrder.removeAll { $0.hasPrefix(prefix) }
    }

    func app(_ id: String?) -> NSImage? {
        guard let id else { return nil }
        if let i = apps[id] { return i }
        guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: u.path)
        i.size = NSSize(width: 22, height: 22)
        apps[id] = i
        return i
    }

    private func make(_ e: Entry, store: Store, side s: CGFloat) -> NSImage {
        let px = Int(s * 4)
        switch e.kind {
        case .image:
            if e.count > 1 {   // several images in one copy: a small stack of the first three
                let png = NSPasteboard.PasteboardType.png.rawValue
                let pics = store.reps(e.id).compactMap { $0.first { $0.type == png }?.file }.prefix(3)
                    .compactMap { picture(store.dir.appendingPathComponent($0), px: px) }.map { NSImage(cgImage: $0, size: .zero) }
                if pics.count > 1 { return stack(pics.map { ($0, true) }, side: s) }
            }
            if let f = e.thumb, let cg = picture(store.dir.appendingPathComponent(f), px: px) {
                return rounded(NSImage(cgImage: cg, size: .zero), side: s)
            }
            return icon(.image, s)
        case .text where s >= 48: return page(e.text.isEmpty && e.hasText ? store.textPrefix(e.id, limit: 900) : e.text, side: s)
        case .text: return icon(.plainText, s)
        case .link:
            // What the copying app carried (link.swift) or Copia fetched (icons.swift): the site's icon in a row, the
            // page's picture where there is room for it (the big window's icons and gallery); neither: the system's link icon.
            let files = s >= 48 ? [e.picture, e.thumb] : [e.thumb, e.picture]
            for f in files.compactMap({ $0 }) {
                if let cg = picture(store.dir.appendingPathComponent(f), px: px) { return rounded(NSImage(cgImage: cg, size: .zero), side: s) }
            }
            // No icon carried: the one Safari shows in its tab is fetched (icons.swift) and drawn when it comes; an
            // older entry asks the first time it is shown.
            if e.thumb == nil { SiteIcons.shared.want(e) }
            return icon(UTType("com.apple.web-internet-location") ?? .url, s)
        case .color:
            let (r, g, b) = rgb(e.title) ?? (128, 128, 128)
            let c = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
            return NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
                let rr = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
                let p = NSBezierPath(roundedRect: rr, xRadius: s * 0.16, yRadius: s * 0.16)
                c.setFill(); p.fill()
                NSColor.white.withAlphaComponent(0.5).setStroke(); p.lineWidth = 1; p.stroke()
                return true
            }
        case .files:
            let cards = fileCards(e, store: store, side: s)
            if e.count == 1 {
                let im = cards[0].0
                return NSImage(size: NSSize(width: s, height: s), flipped: false) { r in drawFinderPicture(im, in: r); return true }
            }
            return stack(cards, side: s)
        case .other: return icon(.data, s)
        }
    }

    /// The first files (one, or up to three), each as Finder draws it (finderpictures.swift): its made picture, or its
    /// icon until the picture comes; a file that is gone: its type's icon by the name it had.
    private func fileCards(_ e: Entry, store: Store, side: CGFloat) -> [(NSImage, Bool)] {
        let paths = filePaths(e, store: store)
        let names = e.text.components(separatedBy: "\n")
        func card(_ i: Int) -> (NSImage, Bool) {
            if i < paths.count, FileManager.default.fileExists(atPath: paths[i]) {
                return (FinderPictures.shared.image(paths[i], side: side), false)
            }
            let ext = (names[min(i, names.count - 1)] as NSString).pathExtension
            return (NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data), false)
        }
        return (0..<max(1, min(3, e.count))).map(card)
    }

    /// A text as Finder pictures a text file: a white page with its first lines in tiny type.
    private func page(_ t: String, side s: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: s, height: s), flipped: true) { _ in
            let h = s * 0.94, w = h * 0.77
            let r = NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h)
            let sh = NSShadow()
            sh.shadowBlurRadius = 1.5; sh.shadowOffset = NSSize(width: 0, height: -0.5)
            sh.shadowColor = NSColor.black.withAlphaComponent(0.3)
            NSGraphicsContext.saveGraphicsState()
            sh.set()
            NSColor.white.setFill()
            NSBezierPath(rect: r).fill()
            NSGraphicsContext.restoreGraphicsState()
            let p = NSMutableParagraphStyle(); p.lineBreakMode = .byWordWrapping
            let size = max(2.2, s / 30)
            NSAttributedString(string: shortText(t, 900), attributes: [
                .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor(white: 0.25, alpha: 1), .paragraphStyle: p,
            ]).draw(with: r.insetBy(dx: w * 0.1, dy: h * 0.08), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
    }

    private func icon(_ t: UTType, _ s: CGFloat) -> NSImage { let i = NSWorkspace.shared.icon(for: t); i.size = NSSize(width: s, height: s); return i }

    /// The paths of a files entry's items, in order (from its stored file URLs).
    private func filePaths(_ e: Entry, store: Store) -> [String] {
        let furl = NSPasteboard.PasteboardType.fileURL.rawValue
        let found = store.reps(e.id).prefix(3).compactMap { $0.first { $0.type == furl } }
            .compactMap { store.data($0).flatMap { String(data: $0, encoding: .utf8) }.flatMap(URL.init(string:))?.path }
        return found.isEmpty ? (e.thumb.map { [$0] } ?? []) : found
    }

    /// A small stack, as Finder draws several files being dragged: the first on top, each next one a step up and to
    /// the right and a little smaller, behind it. Pictures get rounded corners, a hairline and a soft shadow so the
    /// cards stay apart; icons keep their own shapes.
    private func stack(_ cards: [(NSImage, Bool)], side s: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
            let step: CGFloat = 4, n = cards.count
            let span = step * CGFloat(n - 1)
            for k in stride(from: n - 1, through: 0, by: -1) {
                let (im, isPicture) = cards[k]
                let scale = 1 - 0.08 * CGFloat(k)
                let c = NSPoint(x: s / 2 - span / 2 + step * CGFloat(k), y: s / 2 - span / 2 + step * CGFloat(k))
                NSGraphicsContext.saveGraphicsState()
                if isPicture {
                    let box = s * 0.74 * scale
                    let a = im.size.width / max(1, im.size.height)
                    let w = a >= 1 ? box : box * a, h = a >= 1 ? box / a : box
                    let r = NSRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
                    let p = NSBezierPath(roundedRect: r, xRadius: s * 0.08, yRadius: s * 0.08)
                    let sh = NSShadow()
                    sh.shadowBlurRadius = 1.5; sh.shadowOffset = NSSize(width: 0, height: -0.5)
                    sh.shadowColor = NSColor.black.withAlphaComponent(0.3)
                    sh.set()
                    NSColor.white.setFill(); p.fill()
                    NSShadow().set()
                    p.addClip()
                    im.draw(in: r)
                    NSColor.labelColor.withAlphaComponent(0.15).setStroke()
                    p.lineWidth = 0.5; p.stroke()
                } else {
                    let box = s * 0.84 * scale
                    drawFinderPicture(im, in: NSRect(x: c.x - box / 2, y: c.y - box / 2, width: box, height: box))
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
    }

    /// A small copy of a picture file (4 px per point: 2× and a margin), read without decoding the whole picture.
    private func picture(_ u: URL, px: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: px,
            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    /// A picture at 86 % of the cell, corners 16 % of the side, with a hairline edge so white screenshots keep a shape.
    private func rounded(_ im: NSImage, side s: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
            let a = im.size.width / max(1, im.size.height)
            let box = s * 0.86
            let w = a >= 1 ? box : box * a, h = a >= 1 ? box / a : box
            let r = NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h)
            let p = NSBezierPath(roundedRect: r, xRadius: s * 0.12, yRadius: s * 0.12)
            NSGraphicsContext.saveGraphicsState()
            p.addClip()
            im.draw(in: r)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.labelColor.withAlphaComponent(0.15).setStroke()
            p.lineWidth = 0.5
            p.stroke()
            return true
        }
    }
}
