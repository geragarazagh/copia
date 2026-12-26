// The Space preview, Quick Look's way (his word: it must grow out of its item, not appear in the middle; the films:
// Quick Look opens from the icon's rectangle in ~250 ms, most of it in the first ~85 ms, and closes back into it in
// ~130 ms; the content is scaled as one picture, never reflowed or cross-faded). It opens from the row's picture,
// over the list, on the same glass. A text is editable in place with bold and italic (⌘B, ⌘I); its footer counts
// live (characters · words · lines · ≈tokens · size, the numbers that matter for language models); «Revert to
// Original» brings the copy back as it was (ClipBook's Restore). Pictures, files and links open in Quick Look (look.swift).
// Space or Esc closes; the arrows move the selection and the preview follows.
import AppKit

let previewWidth: CGFloat = 640
let previewFooter: CGFloat = 36

final class PreviewController: NSObject, NSTextViewDelegate, NSWindowDelegate {
    weak var panel: PanelController?
    let store: Store
    private(set) var window: PreviewWindow?
    private(set) var entry: Entry?
    private let box = Flipped()          // the container: glass + content, its frame is what moves
    private var glass: NSView!
    private let content = LaidOut()      // the live content
    private let picture = NSImageView()  // the content as one picture while the container moves
    private var textView: NSTextView?
    private var textScroll: NSScrollView?
    private let facts = NSTextField(labelWithString: "")
    private let revert = NSButton(title: L("Revert to Original"), target: nil, action: nil)
    private let ticker = Ticker()
    private var edited = false
    /// The text as it was shown. A letter typed and taken back is no edit: it cost a page's text its HTML and styles.
    private var loaded: NSAttributedString?
    private var changed: Bool {
        guard edited, let ts = textView?.textStorage, let loaded else { return edited }
        return ts.length != loaded.length || ts.string != loaded.string || Self.styles(ts) != Self.styles(loaded)
    }
    /// How the words are styled, by ⌘B, ⌘I or the text's own Font menu. The other attributes AppKit settles by itself as it draws.
    private static func styles(_ s: NSAttributedString) -> [String] {
        var out: [String] = [], last = ""
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, r, _ in
            let f = a[.font] as? NSFont
            let look = "\(f?.fontName ?? "") \(f?.pointSize ?? 0) \(a[.underlineStyle] ?? 0) \(a[.strikethroughStyle] ?? 0) \(a[.foregroundColor] ?? "") \(a[.backgroundColor] ?? "")"
            if look != last { out.append("\(r.location) " + look); last = look }
        }
        return out
    }
    private(set) var finalRect = NSRect.zero   // in the window
    /// Off-screen renders: the preview drawn into a given view instead of a window of its own.
    var host: NSView?

    var isOpen: Bool { entry != nil }

    init(store: Store) {
        self.store = store
        super.init()
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = panelCorner
            g.style = .regular
            glass = g
        } else {
            let v = NSVisualEffectView()
            v.material = .popover; v.state = .active; v.blendingMode = .behindWindow
            v.wantsLayer = true; v.layer?.cornerCurve = .continuous; v.layer?.masksToBounds = true
            glass = v
        }
        box.addSubview(glass)
        box.addSubview(content)
        box.addSubview(picture)
        picture.imageScaling = .scaleAxesIndependently
        content.wantsLayer = true
        content.layer?.masksToBounds = true
        content.layer?.cornerCurve = .continuous
        facts.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        facts.textColor = .secondaryLabelColor
        facts.lineBreakMode = .byTruncatingTail
        revert.bezelStyle = .rounded
        revert.controlSize = .small
        revert.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        revert.target = self
        revert.action = #selector(revertToOriginal)
    }

    // MARK: open and close

    /// Opens the preview of `e` growing out of `from` (the row's picture, in screen points), or, when one is open,
    /// shows `e` in it at once (the arrows: one frame).
    func open(_ e: Entry, from: NSRect, panelRect: NSRect, screen: NSRect) {
        // Stopped first: a text still closing into its row (the arrows gone to a file and back) would take the new one with it.
        if isOpen { ticker.stop(); save(); load(e); place(panelRect: panelRect, screen: screen, from: nil); return }
        load(e)
        place(panelRect: panelRect, screen: screen, from: from)
        let start = startRect(from)
        snapshot()
        setBox(start, picture: true)
        if host == nil { window?.ignoresMouseEvents = false; window?.alphaValue = 1; window?.orderFront(nil) }
        let goal = finalRect
        ticker.run { [weak self] t in
            guard let self else { return false }
            let p = Curve.quickLook(t)
            self.setBox(mix(start, goal, p), picture: p < 1)
            return p < 1
        }
    }

    /// Closes back into the row's picture (`to`, screen points; nil when the row is out of sight: then it fades
    /// with the panel's own leaving motion instead).
    func close(to: NSRect?) {
        guard isOpen else { return }
        save()
        ticker.stop()
        guard let to else { dismiss(); return }
        let from = box.frame, goal = startRect(to)
        snapshot()
        setBox(from, picture: true)
        if let w = window, w.isKeyWindow { panel?.window?.makeKey() }
        ticker.run { [weak self] t in
            guard let self else { return false }
            let d = 0.13, p = Curve.easeInOut(min(1, t / d))
            self.setBox(mix(from, goal, p), picture: true)
            if p >= 1 { self.dismiss() }
            return p < 1
        }
    }

    /// Gone in one frame (the panel is leaving, or another item took its place). Safe to call when nothing is open
    /// and any number of times: the panel's leaving motion always ends here, also after the preview closed by itself.
    func dismiss() {
        guard isOpen else { return }
        save()
        ticker.stop()
        window?.orderOut(nil)
        box.removeFromSuperview()
        entry = nil
    }

    /// The rectangle the preview grows from: the final shape, scaled down into the row's picture, so every frame is
    /// a smaller copy of the last (uniform scale).
    private func startRect(_ screenRect: NSRect) -> NSRect {
        let r = toBox(screenRect)
        let s = min(r.width / finalRect.width, r.height / finalRect.height)
        let w = finalRect.width * s, h = finalRect.height * s
        return NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }

    /// The container at `r`; while moving, the content is one picture scaled with it and the corner scales too.
    private func setBox(_ r: NSRect, picture moving: Bool) {
        box.frame = r
        let local = NSRect(origin: .zero, size: r.size)
        let scale = r.width / max(1, finalRect.width)
        let corner = panelCorner * scale
        glass.frame = local
        if #available(macOS 26.0, *), let g = glass as? NSGlassEffectView { g.cornerRadius = corner }
        else { glass.layer?.cornerRadius = corner }
        picture.frame = local
        picture.isHidden = !moving
        content.isHidden = moving
        if !moving { content.frame = local; content.bounds = NSRect(origin: .zero, size: local.size); layoutContent() }
        content.layer?.cornerRadius = corner
        picture.wantsLayer = true
        picture.layer?.cornerRadius = corner
        picture.layer?.masksToBounds = true
    }

    /// The live content drawn once into a picture.
    private func snapshot() {
        let size = finalRect.size
        content.frame = NSRect(origin: .zero, size: size)
        content.isHidden = false
        content.layoutSubtreeIfNeeded()
        let im = NSImage(size: size)
        if let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            im.addRepresentation(rep)
        }
        picture.image = im
    }

    // MARK: placing

    /// Over the panel, centred on it, 640 pt wide (Spotlight's width), as tall as the content needs within the
    /// screen; the window covers both where it grows from and where it ends, with room for the shadow.
    private func place(panelRect: NSRect, screen: NSRect, from: NSRect?) {
        let h = min(idealHeight(), screen.height - 80)
        var r = NSRect(x: panelRect.midX - previewWidth / 2, y: panelRect.midY - h / 2, width: previewWidth, height: h)
        if r.maxY > screen.maxY - 20 { r.origin.y = screen.maxY - 20 - h }
        if r.minY < screen.minY + 20 { r.origin.y = screen.minY + 20 }
        let frame = (from.map { r.union($0) } ?? r).insetBy(dx: -panelMargin, dy: -panelMargin)   // room for the glass shadow, as the panel
        if let host {
            if box.superview !== host { host.addSubview(box) }
            hostOrigin = frame.origin
            finalRect = toBox(r)
            return
        }
        let w = window ?? makeWindow()
        w.setFrame(frame, display: false)
        if box.superview !== w.contentView { w.contentView?.addSubview(box) }
        finalRect = toBox(r)
        if !ticker.running { setBox(finalRect, picture: false) }
    }

    private var hostOrigin = NSPoint.zero

    /// Screen points to the container's superview (the window's flipped content view, or the render host).
    private func toBox(_ r: NSRect) -> NSRect {
        if let host {
            let p = host.convert(NSPoint(x: r.minX, y: r.maxY), from: nil)
            return NSRect(x: p.x, y: p.y, width: r.width, height: r.height)
        }
        guard let w = window, let cv = w.contentView else { return r }
        let wr = w.convertFromScreen(r)
        return cv.convert(wr, from: nil)
    }

    private func makeWindow() -> PreviewWindow {
        let w = PreviewWindow()
        w.owner = self
        w.delegate = self
        w.contentView = Flipped()
        window = w
        return w
    }

    private func idealHeight() -> CGFloat {
        if let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer {
            // Longer than the preview is tall whatever it says; laying out megabytes to learn that held the app.
            if tv.textStorage?.length ?? 0 > 50_000 { return 560 }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height + 2 * tv.textContainerInset.height
            return max(140, min(560, used + 24 + previewFooter))
        }
        return 420
    }

    // MARK: content

    private func load(_ e: Entry) {
        entry = e
        edited = false
        longCounts = []; countAsked += 1
        for v in content.subviews { v.removeFromSuperview() }
        textView = nil; textScroll = nil
        let size = NSSize(width: previewWidth, height: 400)
        content.frame = NSRect(origin: .zero, size: size)
        if [.text, .link, .color].contains(e.kind) || (e.kind == .other && e.hasText) {
            let sv = EntryTextView.scrollableTextView()
            let tv = sv.documentView as! EntryTextView
            tv.concealed = e.concealed
            sv.drawsBackground = false
            sv.scrollerStyle = .overlay
            tv.drawsBackground = false
            tv.isRichText = true
            tv.allowsUndo = true
            tv.isEditable = e.kind == .text
            tv.textContainerInset = NSSize(width: 14, height: 12)
            tv.usesAdaptiveColorMappingForDarkAppearance = true
            tv.font = .systemFont(ofSize: 15)
            tv.textStorage?.setAttributedString(attributed(e))
            loaded = tv.textStorage.map(NSAttributedString.init(attributedString:))
            tv.delegate = self
            hush([tv], in: sv, e)
            sv.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height - previewFooter)
            tv.frame.size.width = sv.contentSize.width
            tv.autoresizingMask = [.width]
            content.addSubview(sv)
            textView = tv; textScroll = sv
        }
        content.addSubview(footLine)
        content.addSubview(facts)
        revert.sizeToFit()
        content.addSubview(revert)
        content.onLayout = { [weak self] in self?.layoutContent() }
        layoutContent()
        updateFacts()
    }

    private let footLine = Separator()

    /// The content laid out for its current size: the text above, the footer line at the bottom.
    private func layoutContent() {
        let w = content.bounds.width, h = content.bounds.height
        let main = NSRect(x: 0, y: 0, width: w, height: max(0, h - previewFooter))
        textScroll?.frame = main
        footLine.frame = NSRect(x: 0, y: h - previewFooter, width: w, height: 1)
        let rw = revert.frame.width
        revert.frame.origin = NSPoint(x: w - 12 - rw, y: h - previewFooter + (previewFooter - revert.frame.height) / 2)
        facts.frame = NSRect(x: 16, y: h - previewFooter + (previewFooter - 17) / 2, width: w - 32 - (revert.isHidden ? 0 : rw + 8), height: 17)
    }

    /// The stored rich text when there is one, else the plain text in the system font.
    private func attributed(_ e: Entry) -> NSAttributedString {
        let items = store.reps(e.id), reps = items.first ?? []
        // A copy of several texts: all of them, as the row and the search have them; an edit saves what is shown here.
        if items.count > 1 {
            return NSAttributedString(string: e.text.isEmpty && e.hasText ? store.text(e.id) : e.text,
                                      attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor])
        }
        if let a = OpenWith.styledText(items, store: store) { return a }
        let plain = reps.first { $0.type == NSPasteboard.PasteboardType.string.rawValue }.flatMap(store.data)
            .flatMap { String(data: $0, encoding: .utf8) } ?? (e.text.isEmpty && e.hasText ? store.text(e.id) : e.text)
        return NSAttributedString(string: plain, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor])
    }

    /// «2 КБ · 1 162 символа · 180 слов · 3 строки · ≈ 420 токенов», live while editing; an image: its kind,
    /// size, pixels and ≈tokens.
    func updateFacts() { updateFacts(counting: true) }

    /// A text this long is counted off the main thread, once the typing pauses: counted here it held every key for a second.
    private static let long = 100_000
    private var longCounts: [String] = []
    private var countAsked = 0
    private func countLater(_ t: String) {
        countAsked += 1
        let mine = countAsked
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard self?.countAsked == mine else { return }
            let c = TextStats.count(t), lines = t.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            DispatchQueue.main.async {
                guard let self, self.countAsked == mine else { return }
                self.longCounts = [counted(c.chars, "character|characters"), counted(c.words, "word|words"), counted(lines, "line|lines"),
                                   "≈\u{00A0}" + counted(roundTokensUp(c.tokens), "token|tokens")]
                self.updateFacts(counting: false)
            }
        }
    }

    private func updateFacts(counting: Bool) {
        guard let e = entry else { return }
        var parts: [String] = []
        if let tv = textView, tv.textStorage?.length ?? 0 > Self.long {
            if counting { countLater(tv.string) }
            parts = [sizeText(tv.string.utf8.count)] + longCounts
        } else if let tv = textView {
            let t = tv.string
            let lines = t.isEmpty ? 0 : t.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count   // «\r\n» is one character
            parts = [sizeText(t.utf8.count), counted(t.count, "character|characters"), counted(wordCount(t), "word|words"),
                     counted(lines, "line|lines"), "≈\u{00A0}" + counted(roundTokensUp(tokenEstimate(t)), "token|tokens")]
        } else {
            parts = [kindLabel(e)]
            if e.bytes > 0 { parts.append(sizeText(e.bytes)) }
        }
        if let h = e.page.flatMap(URL.init(string:))?.host { parts.append(h) }   // the site it was copied from
        facts.stringValue = parts.joined(separator: "  ·  ")
        revert.isHidden = !(changed || store.hasOriginal(e.id))
        layoutContent()
    }

    // MARK: editing

    func textDidChange(_ n: Notification) {
        edited = true
        updateFacts()
    }

    /// Saves an edited text into the entry (the list shows it at once).
    func save() {
        guard changed, let e = entry, let tv = textView, let ts = tv.textStorage else { return }
        let styled = hasStyle(ts) || store.reps(e.id).first?.contains { $0.type == NSPasteboard.PasteboardType.rtf.rawValue } == true
        let rtf = styled ? ts.rtf(from: NSRange(location: 0, length: ts.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) : nil
        // The pictures in a text go back with it.
        let all = NSRange(location: 0, length: ts.length), rtfd = ts.containsAttachments(in: all) ? ts.rtfd(from: all, documentAttributes: [:]) : nil
        guard store.edit(e.id, plain: rtfd == nil ? tv.string : tv.string.replacingOccurrences(of: "\u{FFFC}", with: ""), rtf: rtf, rtfd: rtfd) else {
            panel?.note(L("The edit was not kept: it could not be written to the disk"))
            return
        }
        edited = false
        loaded = NSAttributedString(attributedString: ts)
        entry = store.entry(e.id)
        Thumbs.shared.forget(e.id)
        panel?.reload()
        panel?.afterChange()
    }

    private func hasStyle(_ s: NSTextStorage) -> Bool {
        var found = false
        for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle] {   // the Font menu's Underline
            s.enumerateAttribute(key, in: NSRange(location: 0, length: s.length)) { v, _, stop in if (v as? Int ?? 0) != 0 { found = true; stop.pointee = true } }
        }
        s.enumerateAttribute(.font, in: NSRange(location: 0, length: s.length)) { v, _, stop in
            if let f = v as? NSFont, !f.fontDescriptor.symbolicTraits.intersection([.bold, .italic]).isEmpty { found = true; stop.pointee = true }
        }
        return found
    }

    @objc func revertToOriginal() {
        guard let e = entry else { return }
        edited = false
        // Only typed and not saved yet: the text goes back to what is kept.
        guard !store.hasOriginal(e.id) || store.revert(e.id) else { panel?.note(L("Nothing was put back: the history could not be written")); return }
        Thumbs.shared.forget(e.id)
        panel?.reload()
        panel?.afterChange()
        if let fresh = store.entry(e.id) {
            entry = fresh
            textView?.textStorage?.setAttributedString(attributed(fresh))
            loaded = textView?.textStorage.map(NSAttributedString.init(attributedString:))
            updateFacts()
        }
    }

    /// ⌘B and ⌘I: the selection's bold or italic turned on, or off when all of it has it (TextEdit's rule).
    func toggle(_ trait: NSFontTraitMask) {
        guard let tv = textView, tv.isEditable, let ts = tv.textStorage else { return }
        let fm = NSFontManager.shared
        let ranges = tv.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        if ranges.isEmpty {   // no selection: what is typed next
            let f = (tv.typingAttributes[.font] as? NSFont) ?? .systemFont(ofSize: 15)
            tv.typingAttributes[.font] = fm.traits(of: f).contains(trait) ? fm.convert(f, toNotHaveTrait: trait) : fm.convert(f, toHaveTrait: trait)
            return
        }
        var all = true
        for r in ranges {
            ts.enumerateAttribute(.font, in: r) { v, _, _ in
                if !fm.traits(of: (v as? NSFont) ?? .systemFont(ofSize: 15)).contains(trait) { all = false }
            }
        }
        guard tv.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: nil) else { return }
        ts.beginEditing()
        for r in ranges {
            ts.enumerateAttribute(.font, in: r) { v, sub, _ in
                let f = (v as? NSFont) ?? .systemFont(ofSize: 15)
                ts.addAttribute(.font, value: all ? fm.convert(f, toNotHaveTrait: trait) : fm.convert(f, toHaveTrait: trait), range: sub)
            }
        }
        ts.endEditing()
        tv.didChangeText()
    }

    var isEditing: Bool { window?.isKeyWindow == true && window?.firstResponder === textView }

    // A click outside both windows hides everything, as the panel alone does.
    func windowDidResignKey(_ n: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let p = self.panel else { return }
            if NSApp.keyWindow !== p.window && NSApp.keyWindow !== self.window { p.hide() }
        }
    }

    // Tests and renders.
    var boxFrame: NSRect { box.frame }
    var textForTest: NSTextView? { textView }
    var factsText: String { facts.stringValue }
    var revertShown: Bool { !revert.isHidden }
    func step(_ dt: Double) { Ticker.advance(dt) }
}

/// A flipped view that lays its subviews out itself on every size change (autoresizing masks in a flipped view
/// moved the footer the wrong way).
final class LaidOut: NSView {
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override func resizeSubviews(withOldSize s: NSSize) { onLayout?() }
}

/// The preview's window: borderless, non-activating (the app in front stays in front), key only when the person
/// clicks into the text to edit it.
final class PreviewWindow: NSPanel {
    weak var owner: PreviewController?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // No window shadow: Liquid Glass draws its own, and the window server's shadow of that soft shape drew a
        // dark hairline ring ~8 pt outside the glass (on-screen trial of v0.1, 2026-11-14).
        hasShadow = false
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }

    override func sendEvent(_ e: NSEvent) {
        if traceEvents, [.keyDown, .leftMouseDown].contains(e.type) {
            FileHandle.standardError.write(Data("preview \(e.type.rawValue) key=\(isKeyWindow) fr=\(String(describing: firstResponder.map { type(of: $0) }))\n".utf8))
        }
        // The first click into the text puts the caret there at once, as in Spotlight's own field: AppKit would spend
        // it on making the window key (NSTextView takes no first mouse), so the person had to click twice (a test
        // machine run, 2026-11-14).
        if e.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(e)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        switch (shortcutKey(e), mods) {
        case ("b", [.command]): owner?.toggle(.boldFontMask); return true
        case ("i", [.command]): owner?.toggle(.italicFontMask); return true
        default: break
        }
        // The text's own editing keys, as an Edit menu would give them (the app has no menu bar to carry them).
        guard isKeyWindow, let tv = firstResponder as? NSTextView else { return super.performKeyEquivalent(with: e) }
        switch (shortcutKey(e), mods) {
        case ("a", [.command]): tv.selectAll(nil)
        case ("c", [.command]): tv.copy(nil)
        case ("x", [.command]): tv.cut(nil)
        case ("v", [.command]): pasteText(into: tv)   // not AppKit's paste: the bidi trap of macOS 26 (panel.swift)
        case ("z", [.command]): tv.undoManager?.undo()
        case ("z", [.command, .shift]): tv.undoManager?.redo()
        default: return super.performKeyEquivalent(with: e)
        }
        return true
    }

    // Esc while editing: the edit is kept and the preview closes into its row; the panel takes the keys again.
    override func cancelOperation(_ sender: Any?) { owner?.panel?.closePreview() }
}

/// The text of an entry. What is copied or cut out of a password manager's copy is marked as that copy is and stays on
/// this Mac: AppKit's own copy wrote it as plain text, and Universal Clipboard carried it to the person's other devices.
final class EntryTextView: NSTextView {
    var concealed = false

    override func copy(_ sender: Any?) { if concealed { copyConcealed() } else { super.copy(sender) } }
    override func cut(_ sender: Any?) {
        guard concealed else { super.cut(sender); return }
        guard isEditable, copyConcealed() else { return }
        insertText("", replacementRange: selectedRange())
    }

    /// Paste from the right-click menu too goes the way ⌘V goes (pasteText): AppKit's own paste reads HTML, and a page's
    /// pictures are then fetched from the network, and on macOS 26 trips over direction marks. A rich copy keeps AppKit's.
    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        guard pb.availableType(from: [.rtfd, .rtf]) == nil, isEditable, let t = pb.string(forType: .string) else { super.paste(sender); return }
        insertText(t, replacementRange: selectedRange())
    }

    @discardableResult func copyConcealed(to pb: NSPasteboard = .general) -> Bool {
        let t = selectedRanges.map { (string as NSString).substring(with: $0.rangeValue) }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !t.isEmpty else { return false }
        pb.prepareForNewContents(with: .currentHostOnly)
        let it = NSPasteboardItem()
        it.setString(t, forType: .string)
        it.setString("", forType: .concealed)
        return pb.writeObjects([it])
    }
}
