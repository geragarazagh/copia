// Open With, there and back. An entry opened in another app is a file Copia made in paste/; what the person writes in it and
// saves is their own work, and it stayed in that hidden folder until a cleaning took it: the history went on giving the old
// text. So a saved file goes back into its entry, as an edit in the Space preview does: the copy as it was is kept once, and
// Revert to Original brings it back. Read when the person leaves the app they saved in, when a window of Copia opens, at
// launch and every hour.
import AppKit
import UniformTypeIdentifiers

enum OpenWith {
    /// The folders of paste/ made for Open With: «<id>_open-<uuid>».
    static func isFolder(_ d: URL) -> Bool { d.lastPathComponent.contains("_open-") }

    /// Takes what was saved back into the history; the entries it changed.
    @discardableResult
    static func takeBack(_ store: Store, now: Date = Date()) -> [Int64] {
        let fm = FileManager.default, root = store.dir.appendingPathComponent("paste")
        var changed: [Int64] = []
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.contains("_open-") {
            let d = root.appendingPathComponent(name)
            // Half a second old: an app may still be writing it.
            guard let saved = Copia.written(d), now.timeIntervalSince(saved) > 0.5, let id = Int64(name.prefix { $0 != "_" }),
                  let e = store.entry(id) else { continue }
            let files = ((try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
                .filter { modified($0).map { $0.timeIntervalSince(saved) > -0.5 } ?? false }   // the save just made
            guard files.contains(where: { take($0, e, store) }) else { continue }
            // Its next save is new again, and its folder lives a day from this one.
            try? fm.setAttributes([.creationDate: saved, .modificationDate: saved], ofItemAtPath: d.path)
            changed.append(id)
        }
        return changed
    }

    static func modified(_ u: URL) -> Date? { try? URL(fileURLWithPath: u.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }

    /// True when the file's content is the entry's now.
    private static func take(_ u: URL, _ e: Entry, _ store: Store) -> Bool {
        if e.kind == .image {
            guard let d = try? Data(contentsOf: u), let png = d.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? d : pngData(d),
                  let src = CGImageSourceCreateWithData(png as CFData, nil), CGImageSourceCreateImageAtIndex(src, 0, nil) != nil,
                  let item = pictureItems(store.reps(e.id)).first(where: { $0.name == u.lastPathComponent })?.item else { return false }
            return store.editPicture(e.id, item: item, png: png)
        }
        guard e.kind != .files else { return false }
        if ["rtf", "rtfd"].contains(u.pathExtension.lowercased()) {
            guard let d = try? Data(contentsOf: u), let a = NSAttributedString(rtf: d, documentAttributes: nil), a.length > 0 else { return false }
            return store.edit(e.id, plain: a.string, rtf: d)
        }
        var enc = String.Encoding.utf8
        guard let t = (try? String(contentsOf: u, encoding: .utf8)) ?? (try? String(contentsOf: u, usedEncoding: &enc)), !t.isEmpty else { return false }
        return store.edit(e.id, plain: t, rtf: nil)
    }

    /// The pictures of an entry with the names their files get (entryFiles) and the item each belongs to.
    static func pictureItems(_ reps: [[Rep]]) -> [(name: String, item: Int, rep: Rep)] {
        let png = NSPasteboard.PasteboardType.png.rawValue
        let pics = reps.enumerated().compactMap { i, r in r.first { $0.type == png && $0.file != nil }.map { (i, $0) } }
        return pics.enumerated().map { k, p in ((pics.count == 1 ? L("Image") : "\(L("Image")) \(k + 1)") + ".png", p.0, p.1) }
    }
}
