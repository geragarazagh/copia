// The icon Safari shows in its tab for a copied link, fetched by Copia itself when the copy carried none (his word
// 2026-12-11, replacing «no network call per link» of 2026-11-14: a convenience call is fine, nothing about the person
// or the content is sent). Safari's archive keeps the first say (link.swift): only a link whose copy brought no icon
// bytes comes here: an archive Safari wrote before its fetch ended, a page whose only favicon is an SVG (which
// LinkPresentation never takes), a bare host copied as text, a link copied from any other app.
//
// What goes out, and nothing else: a plain GET of one page's HTML, read only up to </head>, then a plain GET of the one
// icon file it declares (or /favicon.ico). An ephemeral session: no cookies sent or kept, no cache, no credentials, no
// referrer, no header of Copia's own, a 5 s limit per request, never on the main thread; once per page or site in a run
// of the app, and the icon kept with the entry in Copia's own store, so an entry never asks twice.
//
// Which page is read: the copied page itself only when the copy says a browser already loaded it (it carries
// LinkPresentation's archive, as Safari's address bar writes); any other copied address gives only its site's front
// page. A link pasted in a chat or a mail may be a one-time sign-in or reset link that a GET would spend, and a page
// the person never opened is not announced to its site.
//
// Which icon Safari picks for a tab (measured 2026-12-11 in his Safari's own Favicon Cache against the pages' HTML):
// a rel=icon, never the apple-touch-icon; the first declared whose size is unsaid or at least 32 px (youtube.com:
// the unsized favicon.ico before a 32 px PNG; music.youtube.com: the 32 px PNG after a 16 px favicon.ico;
// geragaraza.com: the 32 px favicon.ico before an unsized SVG); an SVG when that is what comes first (geragaraza.com's
// per-page apps.svg, github.com's favicon.svg); «alternate icon» passed over for the plain one (github.com); with no
// rel=icon at all, /favicon.ico. GitHub's dark octocat is chosen by the page's script, which Copia does not run.
import AppKit
import UniformTypeIdentifiers
import WebKit

/// One icon a page declares with <link rel=… href=…>.
struct DeclaredIcon: Equatable {
    var url: URL
    var size: Int?          // the largest of its «sizes», nil when unsaid or «any»
    var alternate: Bool     // rel="alternate icon": a fallback for browsers without the plain one
    var media: String?
}

/// The page whose head is read for a link's icon: the page itself when a browser already loaded it (`pageLoaded`), or
/// when it is a site's front page anyway; otherwise the site's front page. nil for anything but http(s) with a host.
func iconPage(_ address: String, pageLoaded: Bool) -> URL? {
    guard var c = URLComponents(string: address), let sc = c.scheme?.lowercased(), ["http", "https"].contains(sc),
          let host = c.host, !host.isEmpty else { return nil }
    c.fragment = nil
    c.user = nil; c.password = nil
    let front = (c.path.isEmpty || c.path == "/") && c.query == nil
    if !pageLoaded && !front { c.path = "/"; c.query = nil }
    if c.path.isEmpty { c.path = "/" }
    return c.url
}

/// The icons a page's head declares for a tab (rel tokens holding «icon» itself: not apple-touch-icon, mask-icon or
/// fluid-icon), in the page's order, addresses resolved against <base href> and the page.
func declaredIcons(_ html: String, page: URL) -> [DeclaredIcon] {
    guard let attr = try? NSRegularExpression(pattern: "([a-zA-Z-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
    else { return [] }
    var base = page
    var out: [DeclaredIcon] = []
    // The <link> and <base> tags are found by hand, in one pass: the regular expression «<(link|base)\b([^>]*)>» of
    // before scanned to the end from every «<link» with no «>» after it, quadratic in the 512 KB head a page may send
    // (security pass 2026-12-14). With no «>» after a tag's start no later tag can close either, so the scan ends there.
    var i = html.startIndex
    while let lt = html[i...].firstIndex(of: "<") {
        let start = html.index(after: lt)
        let nameEnd = html.index(start, offsetBy: 4, limitedBy: html.endIndex) ?? html.endIndex
        let tagName = html[start..<nameEnd].lowercased()
        guard tagName == "link" || tagName == "base" else { i = start; continue }
        if nameEnd < html.endIndex, let c = html[nameEnd].unicodeScalars.first,
           c == "_" || CharacterSet.alphanumerics.contains(c) { i = nameEnd; continue }   // «<linkx»: another tag
        guard let gt = html[nameEnd...].firstIndex(of: ">") else { break }
        let a = String(html[nameEnd..<gt])
        i = html.index(after: gt)
        var attrs: [String: String] = [:]
        for am in attr.matches(in: a, range: NSRange(a.startIndex..., in: a)) {
            guard let kr = Range(am.range(at: 1), in: a),
                  let vr = (2...4).lazy.compactMap({ Range(am.range(at: $0), in: a) }).first else { continue }
            attrs[a[kr].lowercased()] = String(a[vr])
        }
        guard let href = attrs["href"].map({ unescapeAttr($0).trimmingCharacters(in: .whitespacesAndNewlines) }),
              !href.isEmpty else { continue }
        if tagName == "base" {
            if out.isEmpty, let b = URL(string: href, relativeTo: page)?.absoluteURL { base = b }
            continue
        }
        let rel = (attrs["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
        guard rel.contains("icon"), let u = URL(string: href, relativeTo: base)?.absoluteURL,
              let sc = u.scheme?.lowercased(), ["http", "https"].contains(sc) else { continue }
        let sizes = (attrs["sizes"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
            .compactMap { $0.split(separator: "x").first.flatMap { Int($0) } }
        out.append(DeclaredIcon(url: u, size: sizes.max(), alternate: rel.contains("alternate"), media: attrs["media"]))
    }
    return out
}

private func unescapeAttr(_ s: String) -> String {
    s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
}

/// The icons to try, Safari's pick first (see the head of this file), then the rest in the page's order, then
/// /favicon.ico of the site the page ended on. `dark`: the Mac's appearance, for icons declared per colour scheme.
func iconChoices(_ declared: [DeclaredIcon], page: URL, dark: Bool) -> [URL] {
    let scheme = dark ? "dark" : "light", other = dark ? "light" : "dark"
    var all = declared.filter { d in
        guard let m = d.media?.lowercased().replacingOccurrences(of: " ", with: "") else { return true }
        return !m.contains("prefers-color-scheme:\(other)") || m.contains("prefers-color-scheme:\(scheme)")
    }
    if all.contains(where: { !$0.alternate }) { all = all.filter { !$0.alternate } + all.filter(\.alternate) }
    // Those big enough for a tab in the page's order, then the smaller ones largest first.
    let fit = { (d: DeclaredIcon) in (d.size ?? 32) >= 32 }
    var urls = all.filter(fit).map(\.url) + all.filter { !fit($0) }.sorted { ($0.size ?? 0) > ($1.size ?? 0) }.map(\.url)
    var c = URLComponents(); c.scheme = page.scheme; c.host = page.host; c.port = page.port; c.path = "/favicon.ico"
    if let ico = c.url, !urls.contains(ico) { urls.append(ico) }
    var seen = Set<URL>()
    return urls.filter { seen.insert($0).inserted }
}

/// A fetched raster icon as a PNG of at most `px` pixels a side: its largest picture (a favicon.ico holds several).
/// nil for anything ImageIO does not read as a picture (an SVG goes to drawSVG, an HTML error page goes nowhere).
func iconPNG(_ d: Data, px: Int = 256) -> Data? {
    guard let src = CGImageSourceCreateWithData(d as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
    var best = 0, bestW = 0
    for i in 0..<CGImageSourceGetCount(src) {
        let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
        let w = (p?[kCGImagePropertyPixelWidth] as? Int) ?? 0, h = (p?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        // A 1 MB file may declare 30 000 × 30 000 pixels; no tab icon is bigger than this, so none is decoded.
        guard w <= 4096, h <= 4096 else { continue }
        if w > bestW { best = i; bestW = w }
    }
    guard bestW > 0, let cg = CGImageSourceCreateThumbnailAtIndex(src, best, [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: min(px, bestW),
        kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
    return png(cg)
}

/// An SVG file: its start names it (an XML prolog or a comment may come first).
func isSVG(_ d: Data) -> Bool {
    String(decoding: d.prefix(2048), as: UTF8.self).range(of: "<svg", options: .caseInsensitive) != nil
}

/// An SVG icon as a PNG of `px` pixels a side, drawn by WebKit, the engine that draws it in Safari's tab. AppKit's own
/// SVG support (NSImage, macOS 14+) skips an SVG's <style>, so astro.build's mark, coloured by CSS and by
/// prefers-color-scheme inside the file, came out as its gradient alone (measured 2026-12-11); WebKit draws it whole
/// on macOS 13 too. The file is shown as an <img> of a page with no address, which WebKit draws as browsers draw any
/// favicon: no script, nothing loaded from anywhere; scripts are off besides, and the page's data is kept nowhere.
/// The picture's transparency comes from two shots, over white and over black: a pixel of colour c and opacity a is
/// a·c + (1 − a) over white and a·c over black, so a = 1 − (white − black) and the premultiplied colour is the black
/// shot itself; exact, and with WebKit's public calls only.
@MainActor
func drawSVG(_ d: Data, dark: Bool, px: Int = 256) async -> Data? {
    let page = SVGPage(px: px, dark: dark)
    let svg = d.base64EncodedString()
    guard let white = await page.shot(svg, over: "#fff"), let black = await page.shot(svg, over: "#000") else { return nil }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let info = CGImageAlphaInfo.premultipliedLast.rawValue, n = px * px * 4
    func pixels(_ img: CGImage) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: n)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                                      space: space, bitmapInfo: info) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
            return true
        }
        return ok ? buf : nil
    }
    guard let w = pixels(white), let b = pixels(black) else { return nil }
    var out = [UInt8](repeating: 0, count: n)
    for i in stride(from: 0, to: n, by: 4) {
        let diff = (Int(w[i]) - Int(b[i]) + Int(w[i + 1]) - Int(b[i + 1]) + Int(w[i + 2]) - Int(b[i + 2])) / 3
        let a = UInt8(max(0, min(255, 255 - diff)))
        out[i] = min(b[i], a); out[i + 1] = min(b[i + 1], a); out[i + 2] = min(b[i + 2], a); out[i + 3] = a
    }
    guard out.contains(where: { $0 != 0 }) else { return nil }   // nothing drawn: not an SVG WebKit could read
    let image = out.withUnsafeMutableBytes { p in
        CGContext(data: p.baseAddress, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4, space: space, bitmapInfo: info)?.makeImage()
    }
    return image.flatMap(png)
}

/// One windowless web view that shows an SVG as an image and takes its picture.
@MainActor
private final class SVGPage: NSObject, WKNavigationDelegate {
    let px: Int, dark: Bool
    private let view: WKWebView
    private var loaded: ((Bool) -> Void)?

    init(px: Int, dark: Bool) {
        self.px = px; self.dark = dark
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: px, height: px), configuration: c)
        super.init()
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.navigationDelegate = self
    }

    func shot(_ svgBase64: String, over bg: String) async -> CGImage? {
        let scheme = dark ? "dark" : "light"
        let html = """
            <!doctype html><html><head><meta name="color-scheme" content="\(scheme)"><style>html,body{margin:0;background:\(bg)}\
            img{display:block;width:\(px)px;height:\(px)px;object-fit:contain}</style></head>\
            <body><img src="data:image/svg+xml;base64,\(svgBase64)"></body></html>
            """
        let ok = await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            var once = false
            let finish = { (r: Bool) in if !once { once = true; k.resume(returning: r) } }
            loaded = finish
            view.loadHTMLString(html, baseURL: nil)
            // A web content process that never answers must not hold the icon forever.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(false) }
        }
        guard ok else { return nil }
        return await withCheckedContinuation { (k: CheckedContinuation<CGImage?, Never>) in
            let sc = WKSnapshotConfiguration()
            sc.rect = NSRect(x: 0, y: 0, width: px, height: px)
            view.takeSnapshot(with: sc) { img, _ in
                k.resume(returning: img?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded?(true); loaded = nil }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loaded?(false); loaded = nil }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loaded?(false); loaded = nil }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { loaded?(false); loaded = nil }
}

private func png(_ cg: CGImage) -> Data? {
    let out = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dst, cg, nil)
    return CGImageDestinationFinalize(dst) ? out as Data : nil
}

/// Fetches links' icons for the app, one request chain per page or site at a time; everything here runs on the main
/// thread but the requests and the decoding.
final class SiteIcons {
    static let shared = SiteIcons()
    /// Set by the app (never in a trial, a test or the command line): until then nothing is fetched.
    var store: Store?
    /// An entry took its icon: its pictures are drawn again.
    var changed: ((Int64) -> Void)?

    private var tried: [Int64: Date] = [:]           // entries asked for, whatever came of it, and when
    private var known: [URL: (file: String?, at: Date)] = [:]   // page or site → the icon file, or nil: none found
    /// Nothing found is asked again after this: the Mac was offline, or the site down, and its links kept the plain icon
    /// until Copia was started anew.
    private static let again: TimeInterval = 3600
    /// The apps that open web pages. Only their copy of an address says that the page was loaded: another app may write the
    /// same metadata for a link nobody opened, and a sign-in or reset link is spent by one request.
    private lazy var browsers: Set<String> = Set((URL(string: "https://example.com").map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? [])
        .compactMap { Bundle(url: $0)?.bundleIdentifier })
    private var waiting: [URL: [Int64]] = [:]         // fetches on their way and the entries waiting for each

    let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 5
        c.timeoutIntervalForResource = 10
        c.httpMaximumConnectionsPerHost = 2
        // CFNetwork would send the person's own languages: one fixed value says nothing about them.
        c.httpAdditionalHeaders = ["Accept-Language": "en"]
        return URLSession(configuration: c)
    }()

    /// A link entry without an icon gets one when its site has one; asked again for the same entry, nothing happens.
    func want(_ e: Entry) {
        // A password manager's copy is never looked up: a secret that reads as a host («fluffy.cat») would otherwise go
        // out in DNS and to that site (security pass 2026-12-14).
        guard self === SiteIcons.shared, let store, e.kind == .link, !e.concealed, e.thumb == nil,
              tried[e.id].map({ Date().timeIntervalSince($0) > Self.again }) ?? true else { return }
        tried[e.id] = Date()
        let loaded = browsers.contains(e.app ?? "") && store.reps(e.id).first?.contains { $0.type == NSPasteboard.PasteboardType.linkMetadata.rawValue } == true
        guard let page = iconPage(e.address, pageLoaded: loaded) else { return }
        if let found = known[page] {
            // The file goes with the last entry that names it (Store.purge): then it is fetched again.
            if let f = found.file, FileManager.default.fileExists(atPath: store.dir.appendingPathComponent(f).path) { take(f, for: [e.id]); return }
            if found.file == nil, Date().timeIntervalSince(found.at) < Self.again { return }
        }
        if let w = waiting[page] { waiting[page] = w + [e.id]; return }
        waiting[page] = [e.id]
        let dir = store.dir, session = session
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        Task.detached(priority: .utility) {
            let file = await fetchIcon(page: page, dark: dark, dir: dir, session: session)
            DispatchQueue.main.async { SiteIcons.shared.fetched(page, file) }
        }
    }

    private func fetched(_ page: URL, _ file: String?) {
        known[page] = (file, Date())
        let ids = waiting.removeValue(forKey: page) ?? []
        if let file { take(file, for: ids) }
    }

    private func take(_ file: String, for ids: [Int64]) {
        guard let store else { return }
        for id in ids where store.setIcon(id, file) { changed?(id) }
    }
}

#if TRIALS
/// The tests' stand-in site lives on 127.0.0.1 (tests/iconserver.py); only a build with trials may reach it.
nonisolated(unsafe) var iconsLoopbackForTests = false
#endif

/// Whether Copia may send a GET to this address for an icon: only to a host on the public internet. A page Copia reads
/// declares its icons and may redirect anywhere, and no web page may make Copia send a request to this Mac's own
/// services (127.0.0.1), the router or a printer on the local network (192.168.x.x, a .local name), which answer
/// requests no browser's page could send them (security pass 2026-12-14). The name is resolved and every address it
/// gives is checked, so a public name that points at a private address is refused too. A link to a local address
/// keeps the system's link icon.
func publicAddress(_ url: URL) -> Bool {
    guard var host = url.host?.lowercased(), !host.isEmpty else { return false }
    #if TRIALS
    if iconsLoopbackForTests && host == "127.0.0.1" { return true }
    #endif
    if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    while host.hasSuffix(".") { host.removeLast() }
    if host.isEmpty || host == "localhost" { return false }
    for suffix in [".localhost", ".local", ".internal", ".home.arpa"] where host.hasSuffix(suffix) { return false }
    if !host.contains(".") && !host.contains(":") { return false }   // a single name: the local network's
    var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
    hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM
    guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return false }
    defer { freeaddrinfo(list) }
    var any = false
    for p in sequence(first: first, next: { $0.pointee.ai_next }) {
        guard let sa = p.pointee.ai_addr else { continue }
        switch Int32(sa.pointee.sa_family) {
        case AF_INET:
            let a = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard publicIPv4(a) else { return false }
        case AF_INET6:
            let b = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { s in
                withUnsafeBytes(of: s.pointee.sin6_addr) { Array($0) }
            }
            guard publicIPv6(b) else { return false }
        default: return false
        }
        any = true
    }
    return any
}

/// Not this Mac, not a private or shared network, not link-local, multicast or reserved (RFC 6890). 198.18.0.0/15
/// (benchmarking) passes: proxy apps in «fake IP» mode (Clash, Surge) answer every name with an address from it, and
/// refusing it would leave their users with no icons at all.
func publicIPv4(_ a: UInt32) -> Bool {
    let blocked: [(UInt32, UInt32)] = [(0x0000_0000, 8), (0x0A00_0000, 8), (0x6440_0000, 10), (0x7F00_0000, 8),
                                       (0xA9FE_0000, 16), (0xAC10_0000, 12), (0xC000_0000, 24), (0xC0A8_0000, 16),
                                       (0xE000_0000, 3)]
    return !blocked.contains { net, bits in a >> (32 - bits) == net >> (32 - bits) }
}

/// The same for IPv6: not ::, ::1, unique-local fc00::/7, link-local fe80::/10 or multicast ff00::/8; an IPv4 address
/// carried inside (::ffff:a.b.c.d, NAT64 64:ff9b::a.b.c.d) is judged as IPv4.
func publicIPv6(_ b: [UInt8]) -> Bool {
    guard b.count == 16 else { return false }
    let v4 = { UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]) }
    if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF { return publicIPv4(v4()) }
    if Array(b[0..<12]) == [0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] { return publicIPv4(v4()) }
    if b[0..<15].allSatisfy({ $0 == 0 }) { return false }   // :: and ::1
    if b[0] & 0xFE == 0xFC || (b[0] == 0xFE && b[1] & 0xC0 == 0x80) || b[0] == 0xFF { return false }
    return true
}

/// A redirect is followed only to an http(s) address `publicAddress` allows; refused, the request ends with the 3xx,
/// which `get` takes as no answer.
final class PublicRedirectsOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {   // no state at all
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let u = request.url, let sc = u.scheme?.lowercased(), ["http", "https"].contains(sc), publicAddress(u)
        else { return nil }
        return request
    }
}

/// Up to `limit` bytes of a GET, or fewer when `enough` says the rest is not needed; nil on a failed request, an
/// answer other than 2xx, or more than `limit` where the whole is needed.
private func get(_ url: URL, accept: String, limit: Int, session: URLSession,
                 enough: ((Data) -> Bool)? = nil) async -> (Data, URL)? {
    guard publicAddress(url) else { return nil }
    var req = URLRequest(url: url)
    req.setValue(accept, forHTTPHeaderField: "Accept")
    guard let (bytes, resp) = try? await session.bytes(for: req, delegate: PublicRedirectsOnly()), let h = resp as? HTTPURLResponse,
          (200..<300).contains(h.statusCode) else { return nil }
    var d = Data()
    do {
        for try await b in bytes {
            d.append(b)
            if d.count % 4096 == 0, enough?(d) == true { break }
            if d.count >= limit { if enough == nil { return nil }; break }
        }
    } catch { return nil }
    return (d, h.url ?? url)
}

/// The icon of one page or site as an image file in the store's folder (link.swift's keepPicture), or nil.
func fetchIcon(page: URL, dark: Bool, dir: URL, session: URLSession) async -> String? {
    let headEnd = { (d: Data) -> Bool in
        let s = String(decoding: d, as: UTF8.self)
        return s.range(of: "</head", options: .caseInsensitive) != nil || s.range(of: "<body", options: .caseInsensitive) != nil
    }
    var declared: [DeclaredIcon] = [], landed = page
    if let (html, at) = await get(page, accept: "text/html", limit: 512 * 1024, session: session, enough: headEnd) {
        landed = at
        var s = String(decoding: html, as: UTF8.self)
        if let r = s.range(of: "<body", options: .caseInsensitive) { s = String(s[..<r.lowerBound]) }
        declared = declaredIcons(s, page: at)
    }
    for u in iconChoices(declared, page: landed, dark: dark).prefix(4) {
        guard let (d, _) = await get(u, accept: "image/*", limit: 1024 * 1024, session: session) else { continue }
        let raster = iconPNG(d)
        var drawn: Data?
        if raster == nil, isSVG(d) { drawn = await drawSVG(d, dark: dark) }
        guard let p = raster ?? drawn, let name = keepPicture(p, dir: dir) else { continue }
        // Touched, so the hourly purge (which spares files younger than ten minutes) cannot take a file that was
        // already there, unnamed, a moment before the entry names it.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.appendingPathComponent(name).path)
        return name
    }
    return nil
}
