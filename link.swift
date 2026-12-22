// A link's title and pictures as the copying app itself put them on the pasteboard, read here with no network call:
// what a copy carries comes first. A link whose copy brought no icon gets the one Safari shows in its tab, fetched by
// icons.swift (his word 2026-12-11); the title and the page's picture are never fetched. Measured 2026-11-14 on macOS
// 27.2 in the agents' own session (cs), real Safari bytes in tests/links/:
// - Safari's address bar (⌘L ⌘C) writes com.apple.linkpresentation.metadata: an archived LPLinkMetadata with the
//   page's title (og:title before <title>) and, when Safari has them, the site's icon and the og:image as bytes
//   inside the archive (github.com: a 120 px PNG icon and a 1024 × 537 JPEG, 62 KB in all). Read with the network
//   denied (sandbox-exec deny network*), both load in under a millisecond: nothing is fetched. A picture Safari had
//   not loaded is only an address in the archive, and its provider is nil: LinkPresentation fetches nothing.
// - Safari's «Copy Link» writes public.url-name (the link's text) beside public.url.
// - A link selected on a page (WebKit, Chromium, Telegram's hidden links) writes public.html holding one <a href>
//   whose text is the whole selection; Telegram's plain text is then «text (address)».
// - Notes writes public.url-name equal to the address itself: that is no title.
// Whose icon it is (measured 2026-12-10 with LPMetadataProvider and his own Safari copies): LinkPresentation's, not
// the tab's. It takes the page's apple-touch-icon before any rel=icon, never an SVG favicon (vite.dev, astro.build,
// htmx.org, lit.dev, gleam.run: SVG only, icon nil, no address either), and an archive Safari made before its fetch
// ended («isIncomplete», geragaraza.com 17:51) holds the icons' addresses with no bytes. Copia shows exactly that:
// what Messages and Notes would show for the same copy; a page's own icon is the page's apple-touch-icon. When the
// archive holds no icon bytes (incomplete, an SVG-only site), icons.swift fetches the tab's icon instead.
import AppKit
import LinkPresentation
import UniformTypeIdentifiers

/// What a copied link carries: its address, its title when the app gave one, the site's icon and the page's picture.
struct LinkInfo: Equatable {
    var url: String
    var title: String?
    var icon: Data?
    var image: Data?
}

extension NSPasteboard.PasteboardType {
    static let linkMetadata = Self("com.apple.linkpresentation.metadata")
}

/// The link one pasteboard item carries, or nil when the item is not a link: either its plain text is one web
/// address (titled by the metadata, else by public.url-name), or one address without its scheme (bareAddress), or
/// its HTML is one link and nothing else.
func linkInfo(_ reps: [Rep], plain: String) -> LinkInfo? {
    func str(_ t: String) -> String? {
        reps.first { $0.type == t }?.data.flatMap { String(data: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let one = plain.trimmingCharacters(in: .whitespacesAndNewlines)
    if isWebAddress(one) {
        var info = LinkInfo(url: one)
        if let d = reps.first(where: { $0.type == NSPasteboard.PasteboardType.linkMetadata.rawValue })?.data,
           let m = linkMetadata(d) {
            info.title = m.title; info.icon = m.icon; info.image = m.image
        }
        if info.title == nil { info.title = str(NSPasteboard.PasteboardType.urlName.rawValue) }
        if let t = info.title, t.isEmpty || sameAddress(t, one) { info.title = nil }
        return info
    }
    // A page's link comes first: its own href, not the detector's guess from its text.
    // One link is a short fragment, not a page.
    guard let h = str(NSPasteboard.PasteboardType.html.rawValue), h.utf8.count <= 64 * 1024, let (href, text) = soleLink(h), !text.isEmpty else {
        return bareAddress(one).map { LinkInfo(url: $0) }
    }
    // The plain text must be that link's text (WebKit, Chromium) or Telegram's «text (address)»: a copy whose
    // plain text says something else is a text that happens to carry a link.
    guard one == text || one == "\(text) (\(href))" else { return nil }
    return LinkInfo(url: href, title: sameAddress(text, href) ? nil : text)
}

func isWebAddress(_ s: String) -> Bool {
    guard !s.isEmpty, !s.contains(where: \.isWhitespace), let u = URL(string: s), let sc = u.scheme?.lowercased(),
          ["http", "https"].contains(sc), u.host != nil else { return false }
    return true
}

/// A web address written without its scheme, as Safari's address bar copies a site it shows by its host alone
/// («music.youtube.com»: only public.utf8-plain-text, no public.url and no metadata; his copy 2026-12-10), as people
/// type them, and as Notes, Messages and Mail underline them: Apple's own link detector decides, so a file name
/// («README.md», «Copia.app», «notes.zip») stays text exactly where those apps leave it plain. The whole text must
/// be that one address; the address it opens is the detector's (https://…), while a paste still gives the text.
func bareAddress(_ s: String) -> String? {
    guard !s.isEmpty, s.count <= 2048, !s.contains(where: \.isWhitespace), !s.contains("://"),
          let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
    let all = NSRange(s.startIndex..., in: s)
    let found = d.matches(in: s, range: all)
    guard found.count == 1, found[0].range == all, let u = found[0].url, let sc = u.scheme?.lowercased(),
          ["http", "https"].contains(sc), u.host != nil, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
    // macOS 13's detector says http:// (measured in mac-13, 2026-12-11), 14 and later https://; Safari opens a host
    // typed without a scheme over https, so that is the address on every system.
    c.scheme = "https"
    return c.url?.absoluteString
}

/// «https://www.github.com/» and «github.com» are the same address as a title: no title at all.
func sameAddress(_ a: String, _ b: String) -> Bool {
    func bare(_ s: String) -> String {
        var t = s.lowercased()
        for p in ["https://", "http://"] where t.hasPrefix(p) { t.removeFirst(p.count) }
        if t.hasPrefix("www.") { t.removeFirst(4) }
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }
    return bare(a) == bare(b)
}

/// The title and the pictures inside Safari's archived LPLinkMetadata. Its providers hold the bytes from the
/// archive; a load that has not answered in a second is given up (it never needed one when measured).
func linkMetadata(_ d: Data) -> (title: String?, icon: Data?, image: Data?)? {
    guard let m = try? NSKeyedUnarchiver.unarchivedObject(ofClass: LPLinkMetadata.self, from: d) else { return nil }
    func load(_ p: NSItemProvider?) -> Data? {
        guard let p, p.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        var out: Data?
        let done = DispatchSemaphore(value: 0)
        _ = p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in out = data; done.signal() }
        guard done.wait(timeout: .now() + 1) == .success, let out,
              let src = CGImageSourceCreateWithData(out as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        return out
    }
    let t = m.title?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (t?.isEmpty == false ? t : nil, load(m.iconProvider), load(m.imageProvider))
}

/// The one <a href="http…"> of an HTML fragment and its text, when that text is all the fragment shows.
func soleLink(_ html: String) -> (String, String)? {
    var h = html
    func has(_ s: String) -> Bool { h.range(of: s, options: .caseInsensitive) != nil }
    // One link ends once. And a pattern is run only when its end is there: thousands of openings with none took ten seconds
    // at 64 KB (measured 2026-12-22).
    guard let end = h.range(of: "</a", options: .caseInsensitive), h.range(of: "</a", options: .caseInsensitive, range: end.upperBound..<h.endIndex) == nil else { return nil }
    for tag in ["head", "style", "script", "title"] where has("</\(tag)") {   // what a browser does not show
        h = h.replacingOccurrences(of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)\\s*>", with: "", options: [.regularExpression, .caseInsensitive])
    }
    if has("-->") { h = h.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression) }
    let anchor = try! NSRegularExpression(pattern: "<a\\b([^>]*)>(.*?)</a\\s*>", options: [.caseInsensitive, .dotMatchesLineSeparators])
    let found = anchor.matches(in: h, range: NSRange(h.startIndex..., in: h))
    guard found.count == 1, let attrs = Range(found[0].range(at: 1), in: h), let inner = Range(found[0].range(at: 2), in: h) else { return nil }
    let href = try! NSRegularExpression(pattern: "\\bhref\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: .caseInsensitive)
    let a = String(h[attrs])
    guard let m = href.firstMatch(in: a, range: NSRange(a.startIndex..., in: a)),
          let r = (1...3).lazy.compactMap({ Range(m.range(at: $0), in: a) }).first else { return nil }
    let url = entities(String(a[r])).trimmingCharacters(in: .whitespacesAndNewlines)
    guard isWebAddress(url) else { return nil }
    let text = visible(String(h[inner]))
    guard visible(h) == text else { return nil }
    return (url, text)
}

/// The text a fragment shows: tags out, entities decoded, runs of white space folded to one space.
private func visible(_ s: String) -> String {
    let t = entities(s.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression))
    return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

private func entities(_ s: String) -> String {
    guard s.contains("&") else { return s }
    var t = s
    for (k, v) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")] {
        t = t.replacingOccurrences(of: k, with: v)
    }
    let num = try! NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);")
    for m in num.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
        guard let r = Range(m.range, in: t), let hexR = Range(m.range(at: 1), in: t), let vR = Range(m.range(at: 2), in: t),
              let v = UInt32(t[vR], radix: t[hexR].isEmpty ? 10 : 16), let u = Unicode.Scalar(v) else { continue }
        t.replaceSubrange(r, with: String(Character(u)))
    }
    return t.replacingOccurrences(of: "&amp;", with: "&")
}

/// An image carried by a link, kept like copied images: one file named by its content, in its own format (a JPEG
/// stays a JPEG: as PNG it would be several times bigger).
func keepPicture(_ d: Data, dir: URL) -> String? {
    guard let src = CGImageSourceCreateWithData(d as CFData, nil), let t = CGImageSourceGetType(src) as String?,
          let ext = UTType(t)?.preferredFilenameExtension else { return nil }
    let name = "images/" + sha(d) + "." + ext
    let url = dir.appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: url.path) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)   // the purge spares it, as in prepare
    } else if !writeFile(d, to: url) { return nil }
    return name
}

/// Apple's own link card, LPLinkView, as Messages, Notes and the share sheet draw a link: the page's picture at its
/// own aspect over a caption tinted from it, with the title and the site. Made from the archived LPLinkMetadata the
/// copying app put on the pasteboard (kept with the entry for pasting), so it holds the picture's bytes and size and
/// draws in the first frame; LPLinkView itself never loads anything (drawn with the network denied, 2026-11-14). Shown
/// at Apple's own size, its intrinsicContentSize: 350 pt wide for github.com, the picture 1.91 : 1 under a caption of
/// 44-56 pt. Only for a link that carried a picture: one with an icon alone stays its text, as before.
func linkCard(_ e: Entry, store: Store) -> LPLinkView? {
    guard e.kind == .link, e.picture != nil,
          let r = store.reps(e.id).first?.first(where: { $0.type == NSPasteboard.PasteboardType.linkMetadata.rawValue }),
          let d = store.data(r),
          let m = try? NSKeyedUnarchiver.unarchivedObject(ofClass: LPLinkMetadata.self, from: d) else { return nil }
    return LPLinkView(metadata: m)
}
