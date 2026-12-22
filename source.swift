// The page a copy came from. A browser writes the page's address beside what was copied, and Copia keeps every type of a
// copy, so nothing is watched, asked for or fetched: the address is read out of the copy itself.
// - Chrome, Edge, Arc, Brave and other Chromium browsers: org.chromium.source-url, the address as text (Chromium's
//   ui/base/clipboard, clipboard_mac.mm and clipboard_constants_mac.mm, read 2026-12-22).
// - Safari: the web archive of the selection, a property list whose main resource carries the page's address (a real copy:
//   tests/links/safari-paragraph.plist).
// Firefox and other apps write neither: their copies have no page. A password manager's copy never gets one.
//
// Show in Browser opens the page at the words that were copied: the address ends in a text fragment (#:~:text=…, WICG
// «URL Fragment Text Directives», Safari 16.1+, Chromium 80+, Firefox 131+), which the browser scrolls to and marks. The
// part after # stays in the browser and is never sent to the site; one that finds nothing, or a browser that does not
// know it, simply opens the page.
import Foundation

/// The http(s) page one copied item came from, or nil. `data` gives a type's bytes.
func sourcePage(_ types: [String], data: (String) -> Data?) -> String? {
    if types.contains("org.chromium.source-url"), let s = data("org.chromium.source-url").flatMap({ String(data: $0, encoding: .utf8) }) {
        return webPage(s)
    }
    guard types.contains("com.apple.webarchive"), let d = data("com.apple.webarchive"),
          let top = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) as? [String: Any],
          let main = top["WebMainResource"] as? [String: Any], let u = main["WebResourceURL"] as? String else { return nil }
    return webPage(u)
}

private func webPage(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    guard let u = URL(string: t), let sc = u.scheme?.lowercased(), ["http", "https"].contains(sc), u.host?.isEmpty == false else { return nil }
    return t
}

/// The page's address that opens at `text`. A short text of one line is named whole; a longer one by its first and last
/// words («start,end»), which also reaches over paragraphs, where a whole quotation would not match. The address alone
/// when the text gives nothing to look for.
func pageAt(_ page: String, text: String) -> String {
    let lines = text.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }.filter { !$0.isEmpty }
    guard let first = lines.first, let last = lines.last else { return page }
    let ends = 4
    var parts = [first]
    if lines.count > 1 || first.count > 10 { parts = [Array(first.prefix(ends)), Array(last.suffix(ends))] }
    let said = parts.map { $0.joined(separator: " ") }
    // A «word» this long is no prose (a script without spaces, a key, encoded data): the page alone.
    guard said.allSatisfy({ $0.count <= 200 }) else { return page }
    let directive = ":~:text=" + said.map(encoded).joined(separator: ",")
    // An address that already points somewhere keeps its own fragment; a directive it carried is replaced.
    let bare = page.range(of: ":~:").map { String(page[..<$0.lowerBound]) } ?? page
    return bare + (bare.contains("#") ? "" : "#") + directive
}

/// Percent-encoded but for letters and digits of ASCII: «-», «,» and «&» are the directive's own marks.
private func encoded(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")) ?? ""
}
