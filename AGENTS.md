# AGENTS.md — Copia

Local macOS clipboard manager in plain Swift + AppKit + SQLite WAL (`~/.local/share/copia/`). No Xcode project; `./build` compiles directly with `swiftc`.

## Architecture

- `main.swift` — entry point, `--login`, `--open-at-login`, `--paste-to`, single-instance guard, calls `runCopiaCLI`.
- `cli.swift` — `copia-cli`: everything the window does (history: list, search, get, copy, paste, edit, revert, reveal, open, delete, deleted, restore, erase; windows: show, hide, window, close-window, queue; every setting: key, position, order, keep, login, allow-paste; status, start, stop, update). History and settings are written to the database as the window writes them; the running app is asked through a 0600 request file in the data folder plus an empty distributed notification (`App.listenForCLI` in app.swift). Concealed items hidden unless `--include-concealed`.
- `finderpictures.swift` — a file's picture as Finder draws it (Quick Look thumbnails in icon mode, the file's icon until and unless one comes). One file kept in step across the author's apps: change it here and in each copy.
- `store.swift` — SQLite WAL store (`copia.sqlite`, `0700`/`0600`) with `entries`, `reps` (`ON DELETE CASCADE`), `originals`, `settings`, content-addressed `images/` & `blobs/`. Once a day it is written anew beside itself (`copia-copy.sqlite`, `writeCopy`/`keepCopy`), and a damaged base is mended from that copy and from all that can still be read of it (`mend`); what is erased or cleaned out by age goes from the copy in the same call (`outOfCopy`): a new way of deleting for good must do that too.
- `model.swift`, `capture.swift`, `link.swift` — pasteboard snapshots, deduplication (`contentKey`), link cards from the copy itself (`com.apple.linkpresentation.metadata`, read with no network).
- `ocr.swift`, `picturetext.swift` — text in copied pictures for the search: Pixlift's Vision recognition (kept in step with Pixlift's `ocr.swift`) run once per picture in a background-priority child process (`Copia --read-pictures`, picture bytes on stdin, text on stdout; it ends with Copia, its pipe never raises SIGPIPE in Copia, and each request, its writing included, has one time limit), stored in `picture_text`; old history only on a quiet Mac on power; a match, in a picture or deep in a text, shows its line on the find highlight (`FoundLines`). The same stored text is what Paste as Plain Text and Copy as Plain Text give for a picture (`pictureWords`, model.swift).
- `source.swift` — the page a text or picture was copied from, read out of the copy itself (Chromium's `org.chromium.source-url`, Safari's web archive), kept in `entries.url`; Show in Browser (⌘R) opens it at the copied words by a text fragment.
- `icons.swift` — a link's tab icon (Safari's pick) fetched when the copy carried none: one page head and one icon file, ephemeral session, no cookies.
- `copy.swift`, `paste.swift` — one-write multi-paste (`writeObjects`), concealed/host-only preservation, `CGEventPostToPid` + `--paste-to PID` fresh-process TCC helper.
- `panel.swift`, `place.swift`, `rows.swift`, `preview.swift`, `motion.swift` — Spotlight-style `⌥⌘C` panel, 15 Grids-aligned places with soft-magnet drag, search in SQLite (`instr()` over folded text in `search_text` and `picture_text`), the editable preview of a text.
- `look.swift` — Space on a file, a picture or a link in either window: the system's own Quick Look panel (`QLPreviewPanel`), as Finder shows it; a link is given as a `.webloc`, whose page Quick Look loads. No viewer of our own: `QLPreviewView`, the embeddable one, turns a Markdown file page by page and is left only in the Gallery view. Over the panel it takes the keys without activating Copia (`.nonactivatingPanel`), so Return still pastes into the app in front.
- `queue.swift`, `deck.swift`, `drag.swift`, `shelf.swift` — `⌃⌥C` Paste Queue floating deck with zero-Accessibility promised-data sequential `⌘V`. Its key with rows picked in the panel or the big window puts them in by their numbers (`App.queueKey`, `queueOrder` in `selection.swift`).
- `layouts.swift` — a search that finds nothing is read again on the other keyboard layouts turned on («ghbdtn» finds «привет»); `Store.find`.
- `openwith.swift` — what a person saves in another app after Open With goes back into the entry, as an edit does (`paste/<id>_open-…`).
- `browser.swift`, `views.swift`, `settings.swift`, `keys.swift` — Finder-style big window (`⌘,`) and Settings pane.

## Build & Test

- `./build` — builds ad-hoc signed `Copia.app` (`-target arm64-apple-macos13.0`). Works with Xcode Command Line Tools alone (falls back to `iconutil` from `docs/icon.png`). Full Xcode is used for vector `Assets.car` (required when `SIGN_ID` is set).
- `./test` — off-screen tests of what guards the history or once broke (store, deleting, queue, capture, copy). `$TMPDIR/copia-tests qlcrash` opens and closes Quick Look and the preview over the panel and shows windows: a test machine only.

## Invariants

- **Privacy**: concealed password-manager items (`concealed = 1`) always stay concealed and `currentHostOnly` when copied back; CLI hides them unless `--include-concealed` is passed.
- **Network**: Sparkle's EdDSA-verified appcast and the link icon fetch of `icons.swift` (the site of a copied link gets a plain request for its page head and icon; public addresses only, never for a password manager's copy), and the page of a link looked at in Quick Look (Space, or the arrows while it is open; loaded by the system, never before, never for a password manager's copy), nothing else; no telemetry, no analytics. Text in pictures is read on the Mac (Vision), never sent.
- **No new permission**: picture text is read only from picture bytes Copia already keeps; the files of a Finder copy are never opened.
- **UI**: English-only, Liquid Glass on macOS 26+, system accent colour, minimum big-window size worked out from its content (about 890 × 708 pt, less on a small screen) without scrollbars in Settings.
- **Customizing locally**: edit source, run `./build`, replace `/Applications/Copia.app` (your database in `~/.local/share/copia` stays intact).
