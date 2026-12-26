// Space on a file, a picture or a link: the system's own Quick Look panel, the one Finder shows, for both windows. So whatever
// Finder can show is shown here, the same way: every kind of file, the size it takes, the title bar, Open With, Share, a
// video's player, a link's live page. (Until 2026-12-26 the ⌥⌘C panel had a viewer of its own around QLPreviewView's compact
// style: a Markdown file could only be turned page by page, and a video had another player.) Only a text, which is edited in
// place, a colour and what has no file keep the preview of preview.swift.
import AppKit
import Quartz

final class Look: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private let store: Store
    /// The entries to show, in order.
    var picked: () -> [Entry] = { [] }
    /// The entry's picture on the screen: Quick Look zooms out of it and back into it (its own motion). Nil: it fades.
    var rect: (Int64) -> NSRect? = { _ in nil }
    /// A key pressed over Quick Look: true when the window under it took it.
    var key: (NSEvent) -> Bool = { _ in false }

    private(set) var ids: [Int64] = []     // whose each of the files is: an entry of several files or pictures gives several
    private var urls: [URL] = []
    /// Where it opens; nil keeps Quick Look's own place.
    private var start: Int64?
    /// One file per entry for as long as the window lives: Quick Look finds the item again by its URL to zoom out of
    /// its picture (a new temporary file on every call made it fade in instead; test machine, 2026-11-14).
    private var files: [Int64: (digest: String, urls: [URL])] = [:]   // the digest: an edited text is another file
    private var concealed: Set<Int64> = []

    init(store: Store) { self.store = store }

    /// The page a link opens, when Quick Look may load it: that happens when it is looked at (Space, or the arrows while Quick Look
    /// is open, as in Finder), never before, and never for a password manager's copy, where a secret that reads as a host («fluffy.cat») is a link too.
    static func page(_ e: Entry) -> URL? {
        guard e.kind == .link, !e.concealed, let u = URL(string: e.address), ["http", "https"].contains(u.scheme?.lowercased()), u.host != nil else { return nil }
        return u
    }

    /// Whether Quick Look shows it in the ⌥⌘C panel; the rest is preview.swift's.
    static func shows(_ e: Entry) -> Bool { e.kind == .image || e.kind == .files || page(e) != nil }

    /// Each picked entry as real files (a text as a .txt or .rtf, a link as the .webloc Finder keeps one in, made in paste/, which
    /// lives 24 h; Quick Look has an Open With button of its own, and what is saved there comes back: openwith.swift).
    func refresh() {
        urls = []; ids = []
        for e in picked() {
            var made = files[e.id].flatMap { $0.digest == e.digest && $0.urls.allSatisfy {   // one written in since is not what the entry holds (Revert to Original)
                let d = $0.deletingLastPathComponent()
                return FileManager.default.fileExists(atPath: $0.path) && !(OpenWith.isFolder(d) && (OpenWith.worked(d) || !OpenWith.saved(d).files.isEmpty))
            } ? $0.urls : nil }
            if made == nil {
                made = Look.page(e).flatMap { Drag.webloc(e, url: $0, store: store) }.map { [$0] }
                    ?? entryFiles(e, store: store, forOpening: true, toEdit: true, looked: true)
                files[e.id] = (e.digest, made!)
            }
            if e.concealed { concealed.insert(e.id) }
            urls += made!
            ids += made!.map { _ in e.id }
        }
    }

    /// Quick Look starts at `id`, now and when it asks again as it opens (it takes its place from the data source anew).
    func take(_ p: QLPreviewPanel, at id: Int64? = nil) {
        if let id { start = id }
        p.dataSource = self
        p.delegate = self
        show(p)
    }

    /// What it holds has changed.
    func show(_ p: QLPreviewPanel) {
        refresh()
        p.reloadData()
        if let i = start.flatMap(ids.firstIndex) { p.currentPreviewItemIndex = i }
    }

    func leave(_ p: QLPreviewPanel) {
        start = nil
        if p.dataSource === self { p.dataSource = nil }
        if p.delegate === self { p.delegate = nil }
        // A password's text was made a file only to be looked at: it goes with the look, not a day later.
        // A minute later: its own Open With button may have handed the file to another app.
        let gone = concealed.flatMap { id in (files.removeValue(forKey: id)?.urls ?? []).filter { $0.path.contains("/paste/\(id)_") } }
        concealed = []
        guard !gone.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            for d in gone.map({ $0.deletingLastPathComponent() }) where OpenWith.saved(d).files.isEmpty && !OpenWith.worked(d) { try? FileManager.default.removeItem(at: d) }
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt i: Int) -> QLPreviewItem! { urls.indices.contains(i) ? urls[i] as NSURL : nil }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let u = item.previewItemURL, let i = urls.firstIndex(of: u) else { return .zero }
        return rect(ids[i]) ?? .zero
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle e: NSEvent!) -> Bool { key(e) }
}
