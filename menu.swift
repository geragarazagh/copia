// The right-click menu of an item, one for the panel and the big window (his answer 2026-11-15 ~15:35: «one order for
// every kind», kind-only items added in their place, never a menu reordered by kind: «нелогично»):
//   Paste, Paste as Plain Text | Copy, Copy as Plain Text | Share…, Open With, [Open in Browser: links],
//   [Show in Finder ⌘R: files], [Show in Browser ⌘R: texts and pictures copied from a page] | Delete
// The keys beside the items are the person's own (Settings). macOS's own words, no icons (AppKit on macOS 27 draws none
// in such menus, Spotlight's clipboard menu has none). A right click on a row outside the selection picks that row
// first, as in Finder; the menu then acts on the whole selection. On empty space: Open Copia Window, Clear History…,
// Settings… (the panel; the big window keeps Finder's view menu there).
import AppKit
import UniformTypeIdentifiers

/// The verbs of the item menu, as the window's own selectors.
struct ItemVerbs {
    var paste, pastePlain, copy, copyPlain, share, openInBrowser, showInFinder, showInBrowser, revert, delete: Selector
}

/// The item menu for these picks, in the one fixed order.
/// `pastes`: Paste's key pastes in this window; in the big window it copies, and the menu showed it beside Paste.
func makeItemMenu(_ picked: [Entry], target: AnyObject, verbs v: ItemVerbs, keys: Keys, openWith: NSMenu, store: Store, pastes: Bool = true) -> NSMenu {
    let m = NSMenu()
    m.autoenablesItems = false
    func add(_ title: String, _ action: Selector, _ key: HotKey? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        if let key { dressMenuKey(it, key) }
        it.target = target
        m.addItem(it)
        return it
    }
    let hasPlain = Copia.hasPlainText(picked, store: store)
    _ = add(L("Paste"), v.paste, pastes ? keys.paste : nil)
    add(L("Paste as Plain Text"), v.pastePlain, keys.plain == .fn || !pastes ? nil : HotKey(code: keys.paste.code, mods: keys.paste.mods | keys.plain.carbon))
        .isEnabled = hasPlain
    m.addItem(.separator())
    _ = add(L("Copy"), v.copy, keys.copy)
    add(L("Copy as Plain Text"), v.copyPlain, HotKey(code: 8, mods: 2048 | 512 | 256)).isEnabled = hasPlain   // ⌥⇧⌘C
    m.addItem(.separator())
    _ = add(L("Share…"), v.share)
    let open = NSMenuItem(title: L("Open With"), action: nil, keyEquivalent: "")
    open.submenu = openWith
    open.isEnabled = !openWith.items.isEmpty
    m.addItem(open)
    if !picked.isEmpty && picked.allSatisfy({ $0.kind == .link }) { _ = add(L("Open in Browser"), v.openInBrowser) }
    if !picked.isEmpty && picked.allSatisfy({ $0.kind == .files }) { _ = add(L("Show in Finder"), v.showInFinder, HotKey(code: 15, mods: 256)) }   // ⌘R
    if !picked.isEmpty && picked.allSatisfy({ $0.page != nil }) { _ = add(L("Show in Browser"), v.showInBrowser, HotKey(code: 15, mods: 256)) }   // ⌘R
    m.addItem(.separator())
    // A picture changed in another app: Quick Look, which shows it, has no such button as a text's preview has.
    if !picked.isEmpty && picked.allSatisfy({ store.hasOriginal($0.id) }) { _ = add(L("Revert to Original"), v.revert) }
    _ = add(L("Delete"), v.delete, keys.delete)
    return m
}

/// The entries as they were copied; false when one could not be written.
func revertToOriginal(_ picked: [Entry], store: Store) -> Bool {
    var ok = true
    for e in picked where store.hasOriginal(e.id) {
        if store.revert(e.id) { Thumbs.shared.forget(e.id) } else { ok = false }
    }
    return ok
}

/// Each link's page in the default browser.
func openInBrowser(_ picked: [Entry]) {
    for e in picked where e.kind == .link {
        if let u = URL(string: e.address), u.scheme != nil { NSWorkspace.shared.open(u) }
    }
}

/// The pages texts and pictures were copied from, in the default browser: a text's at the words copied (source.swift).
func showInBrowser(_ picked: [Entry], store: Store) {
    for e in picked {
        guard let page = e.page else { continue }
        let text = e.kind == .text ? (e.text.isEmpty && e.hasText ? store.text(e.id) : e.text) : ""
        if let u = URL(string: pageAt(page, text: text)) ?? URL(string: page) { NSWorkspace.shared.open(u) }
    }
}

/// The copied files, selected in Finder (those still there); false when there are none.
@discardableResult
func showInFinder(_ picked: [Entry], store: Store) -> Bool {
    let urls = picked.filter { $0.kind == .files }.flatMap { entryFiles($0, store: store) }
        .filter { FileManager.default.fileExists(atPath: $0.path) }
    if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    return !urls.isEmpty
}

extension PanelController: NSMenuDelegate {
    static let verbs = ItemVerbs(paste: #selector(menuPaste), pastePlain: #selector(menuPastePlain), copy: #selector(menuCopy),
                                 copyPlain: #selector(menuCopyPlain), share: #selector(menuShare), openInBrowser: #selector(menuOpenInBrowser),
                                 showInFinder: #selector(menuShowInFinder), showInBrowser: #selector(menuShowInBrowser),
                                 revert: #selector(menuRevert), delete: #selector(menuDelete))

    func contextMenu(row: Int) -> NSMenu? {
        guard row >= 0, row < rows.count, case .entry(let i) = rows[row] else { return emptyMenu() }
        let id = shown[i].id
        if !sel.contains(id) { sel.click(id); selectionChanged() }
        let picked = entries(sel.order)
        menuRow = row
        return makeItemMenu(picked, target: self, verbs: Self.verbs, keys: keys, openWith: openWithMenu(picked), store: store)
    }

    /// Empty space in the panel.
    func emptyMenu() -> NSMenu {
        let m = NSMenu()
        for (t, a) in [(L("Open Copia Window"), #selector(menuOpenWindow)), (L("Clear History…"), #selector(menuClearHistory)),
                       (L("Settings…"), #selector(menuSettings))] {
            let it = m.addItem(withTitle: t, action: a, keyEquivalent: a == #selector(menuSettings) ? "," : "")
            it.target = self
        }
        return m
    }

    @objc func menuOpenWindow() { openBrowser?(.all) }
    @objc func menuClearHistory() { clearHistory() }
    @objc func menuSettings() { openBrowser?(.settings) }
    @objc func menuPaste() { pasteSelection(plain: false) }
    @objc func menuPastePlain() { pasteSelection(plain: true) }
    @objc func menuCopy() { copySelection() }
    @objc func menuOpenInBrowser() { openInBrowser(entries(sel.order)); hide() }
    @objc func menuShowInFinder() {
        let picked = entries(sel.order)
        // ⌘R on a text, or on a file that is gone: the panel went and nothing came.
        if showInFinder(picked, store: store) { hide() } else if picked.contains(where: { $0.kind == .files }) { note(L("The file is not there any more")) }
    }
    @objc func menuShowInBrowser() { showInBrowser(entries(sel.order), store: store); hide() }
    /// ⌘R: where the picks are or came from, files in Finder, texts and pictures from a page in the browser.
    func showOrigin() {
        settlePicks()
        let picked = entries(sel.order)
        if !picked.isEmpty && picked.allSatisfy({ $0.page != nil }) { menuShowInBrowser() }
        else if !picked.isEmpty && picked.allSatisfy({ $0.kind == .link }) { menuOpenInBrowser() }
        else { menuShowInFinder() }
    }

    /// Every picked text as plain text, joined by a new line (files give their names, pictures their text); it joins the paste
    /// queue as plain text, as any copy joins it.
    @objc func menuCopyPlain() {
        settlePicks()
        let picked = sel.order
        let es = picked.compactMap(entry)
        let t = Copia.plainText(es, store: store)
        guard !t.isEmpty else { noteNoText(es); return }
        let own = Copia.writePlain(t, concealed: es.contains(where: \.concealed), to: pasteboard); monitor?.ownCount = own
        used(picked)
        copied(picked, true)
        hide()
    }

    /// The system's share sheet from the row: texts as text, images and files as files.
    @objc func menuShare() {
        let picked = entries(sel.order)
        let items = entryShareItems(picked, store: store)
        guard !items.isEmpty, let r = menuRow, r < rows.count else { return }
        let picker = NSSharingServicePicker(items: items)
        picker.show(relativeTo: view.table.rect(ofRow: r), of: view.table, preferredEdge: .maxX)
    }

    @objc func menuDelete() { deleteSelection() }
    @objc func menuRevert() {
        preview.save()
        if !revertToOriginal(entries(sel.order), store: store) { note(L("Nothing was put back: the history could not be written")) }
        reload()
        renewPreview()
        afterChange()
    }

    /// The apps that open the item (the system's default first), as Finder's Open With lists them.
    func openWithMenu(_ picked: [Entry]) -> NSMenu { makeOpenWithMenu(picked, store: store, target: self, action: #selector(openWith(_:))) }

    @objc func openWith(_ it: NSMenuItem) {
        guard let (app, e) = it.representedObject as? (URL, Entry) else { return }
        preview.save()
        hide()
        openEntry(e, with: app, store: store)
    }
}

/// Open With's submenu, one for the panel and the big window. The apps are asked for by the kind of file: the menu used to
/// write the item into a file just to ask, a password's text too, whether or not an app was then chosen.
func makeOpenWithMenu(_ picked: [Entry], store: Store, target: AnyObject, action: Selector) -> NSMenu {
    let m = NSMenu()
    guard picked.count == 1, let e = picked.first else { return m }
    let ws = NSWorkspace.shared, def: URL?
    var apps: [URL]
    if e.kind == .files {
        guard let u = entryFiles(e, store: store).first else { return m }
        def = ws.urlForApplication(toOpen: u); apps = ws.urlsForApplications(toOpen: u)
    } else {
        let reps = store.reps(e.id), rtf = reps.first?.contains { $0.type == NSPasteboard.PasteboardType.rtf.rawValue } == true
        let pictures = reps.first?.contains { $0.type == OpenWith.flatRTFD } == true && OpenWith.styledText(reps, store: store).map { $0.containsAttachments(in: NSRange(location: 0, length: $0.length)) } == true
        let t: UTType = e.kind == .image ? .png : pictures ? .rtfd : rtf ? .rtf : .plainText
        def = ws.urlForApplication(toOpen: t); apps = ws.urlsForApplications(toOpen: t)
    }
    if let def { apps.removeAll { $0 == def }; apps.insert(def, at: 0) }
    for a in apps.prefix(12) {
        let it = NSMenuItem(title: FileManager.default.displayName(atPath: a.path).replacingOccurrences(of: ".app", with: ""), action: action, keyEquivalent: "")
        it.target = target
        it.representedObject = (a, e)
        let icon = ws.icon(forFile: a.path)
        icon.size = NSSize(width: 16, height: 16)
        it.image = icon   // Finder's Open With shows the apps' icons
        // macOS 27 hides menu images unless the item asks (seen on 27.2 in the agents' session, 2026-11-14)
        if #available(macOS 27.0, *) { it.preferredImageVisibility = .visible }
        m.addItem(it)
        if a == def && apps.count > 1 { m.addItem(.separator()) }
    }
    return m
}

func openEntry(_ e: Entry, with app: URL, store: Store) {
    let urls = entryFiles(store.entry(e.id) ?? e, store: store, forOpening: true, toEdit: true)
    if !urls.isEmpty { NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
}

/// A title as a file's name: no path, no colon (Finder shows it as a slash), and no dot in front, which hides the file.
func fileName(_ title: String, _ n: Int) -> String {
    String(String(shortText(title, n).unicodeScalars.filter { $0.properties.generalCategory != .control }.map(Character.init)).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        .drop { $0 == "." || $0.isWhitespace }).trimmingCharacters(in: .whitespaces)
}

/// Real files for an entry: its own files, its pictures as PNG files, or (to open a text) the text as a file;
/// made in paste/, which lives 24 h, like the files of a copy; a month when it is opened in another app (cleanPasteFolder).
/// `toEdit`: opened in an app that may save into it (openwith.swift).
func entryFiles(_ e: Entry, store: Store, forOpening: Bool = false, toEdit: Bool = false, looked: Bool = false) -> [URL] {
    let furl = NSPasteboard.PasteboardType.fileURL.rawValue
    let reps = store.reps(e.id)
    let own = reps.compactMap { $0.first { $0.type == furl } }.compactMap { store.data($0).flatMap { String(data: $0, encoding: .utf8) }.flatMap(URL.init(string:)) }
    if !own.isEmpty { return own }
    let folder = Copia.pasteFolder(store, e.id, toEdit: toEdit)
    let pics = OpenWith.pictureItems(reps)
    guard !pics.isEmpty || forOpening else { return [] }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if !pics.isEmpty {
        let made = pics.compactMap { p -> URL? in
            let dst = folder.appendingPathComponent(p.name)
            return (try? FileManager.default.copyItem(at: store.dir.appendingPathComponent(p.rep.file!), to: dst)) != nil ? dst : nil
        }
        if toEdit { OpenWith.handedOut(folder, e, looked: looked) }
        return made
    }
    // Several texts in one copy: all of them, as the preview shows them; the first one's styles stood for the whole.
    let rtf = reps.count > 1 ? nil : reps.first?.first { $0.type == NSPasteboard.PasteboardType.rtf.rawValue }
    // A password manager's copy names no file after itself: a name is seen in Finder and stays in its recents.
    let name = e.concealed ? "" : fileName(e.title, 40)
    let dst = folder.appendingPathComponent((name.isEmpty ? L("Text") : name) + (rtf != nil ? ".rtf" : ".txt"))
    if toEdit, let a = OpenWith.styledText(reps, store: store), a.containsAttachments(in: NSRange(location: 0, length: a.length)),
       let w = a.rtfdFileWrapper(from: NSRange(location: 0, length: a.length), documentAttributes: [:]) {
        // With its pictures: as .rtf they were gone from the file, and then from the entry it was saved back into.
        let package = dst.deletingPathExtension().appendingPathExtension("rtfd")
        if (try? w.write(to: package, options: .atomic, originalContentsURL: nil)) != nil {
            OpenWith.handedOut(folder, e, looked: looked)
            return [package]
        }
    }
    if let rtf, let d = store.data(rtf) { try? d.write(to: dst) } else {
        let t = e.text.isEmpty && e.hasText ? store.text(e.id) : e.text
        try? Data(t.utf8).write(to: dst)
    }
    if toEdit { OpenWith.handedOut(folder, e, looked: looked) }
    return [dst]
}

/// Share items for picked entries: files/images as URLs, small inline text directly, and large offloaded text as a
/// lazy `NSItemProvider` that reads SQLite off the main thread only when a sharing service actually requests it.
func entryShareItems(_ picked: [Entry], store: Store) -> [Any] {
    let dir = store.dir
    return picked.flatMap { e -> [Any] in
        switch e.kind {
        case .image, .files:
            return entryFiles(e, store: store)
        default:
            if !e.text.isEmpty || !e.hasText { return [e.text] }
            let id = e.id
            let provider = NSItemProvider()
            if !e.title.isEmpty, !e.concealed { provider.suggestedName = e.title }
            provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    let text = Store.readTexts([id], in: dir)[id] ?? ""
                    done(Data(text.utf8), nil)
                }
                return nil
            }
            return [provider]
        }
    }
}
