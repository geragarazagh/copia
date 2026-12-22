# AGENTS.md — Copia

Local macOS clipboard manager in plain Swift + AppKit + SQLite WAL (`~/.local/share/copia/`). No Xcode project; `./build` compiles directly with `swiftc`.

## Architecture

- `main.swift` — entry point, `--login`, `--open-at-login`, `--paste-to`, single-instance guard, calls `runCopiaCLI`.
- `cli.swift` — `copia-cli`: everything the window does (history: list, search, get, copy, paste, edit, revert, reveal, open, delete, deleted, restore, erase; windows: show, hide, window, close-window, queue; every setting: key, position, order, keep, login, allow-paste; status, start, stop, update). History and settings are written to the database as the window writes them; the running app is asked through a 0600 request file in the data folder plus an empty distributed notification (`App.listenForCLI` in app.swift). Concealed items hidden unless `--include-concealed`.
- `finderpictures.swift` — a file's picture as Finder draws it (Quick Look thumbnails in icon mode, the file's icon until and unless one comes). One file kept in step across the author's apps: change it here and in each copy.
- `store.swift` — SQLite WAL store (`copia.sqlite`, `0700`/`0600`) with `entries`, `reps` (`ON DELETE CASCADE`), `originals`, `settings`, content-addressed `images/` & `blobs/`.
- `model.swift`, `capture.swift`, `link.swift` — pasteboard snapshots, deduplication (`contentKey`), link cards from the copy itself (`com.apple.linkpresentation.metadata`, read with no network).
- `ocr.swift`, `picturetext.swift` — text in copied pictures for the search: Pixlift's Vision recognition (kept in step with Pixlift's `ocr.swift`) run once per picture in a background-priority child process (`Copia --read-pictures`, picture bytes on stdin, text on stdout; it ends with Copia, its pipe never raises SIGPIPE in Copia, and each request, its writing included, has one time limit: `copia-tests readerfaults APP`), stored in `picture_text`; old history only on a quiet Mac on power; a match, in a picture or deep in a text, shows its line on the find highlight (`FoundLines`).
- `source.swift` — the page a text or picture was copied from, read out of the copy itself (Chromium's `org.chromium.source-url`, Safari's web archive), kept in `entries.url`; Show in Browser (⌘R) opens it at the copied words by a text fragment.
- `ocr.swift`, `picturetext.swift` — text in copied pictures for the search: Pixlift's Vision recognition (kept in step with Pixlift's `ocr.swift`) run once per picture in a background-priority child process (`Copia --read-pictures`, picture bytes on stdin, text on stdout; it ends with Copia, its pipe never raises SIGPIPE in Copia, and each request, its writing included, has one time limit: `copia-tests readerfaults APP`), stored in `picture_text`; old history only on a quiet Mac on power; a match shows its line on the find highlight.
- `ocr.swift`, `picturetext.swift` — text in copied pictures for the search: Pixlift's Vision recognition (kept in step with Pixlift's `ocr.swift`) run once per picture in a background-priority child process (`Copia --read-pictures`, picture bytes on stdin, text on stdout; it ends with Copia, its pipe never raises SIGPIPE in Copia, and each request, its writing included, has one time limit: `copia-tests readerfaults APP`), stored in `picture_text`; old history only on a quiet Mac on power; a match shows its line on the find highlight. The same stored text is what Paste as Plain Text and Copy as Plain Text give for a picture (`pictureWords`, model.swift).
- `icons.swift` — a link's tab icon (Safari's pick) fetched when the copy carried none: one page head and one icon file, ephemeral session, no cookies.
- `copy.swift`, `paste.swift` — one-write multi-paste (`writeObjects`), concealed/host-only preservation, `CGEventPostToPid` + `--paste-to PID` fresh-process TCC helper.
- `panel.swift`, `place.swift`, `rows.swift`, `preview.swift`, `motion.swift` — Spotlight-style `⌥⌘C` panel, 15 Grids-aligned places with soft-magnet drag, search in SQLite (`instr()` over folded text in `search_text` and `picture_text`), Quick Look/editable preview.
- `queue.swift`, `deck.swift`, `drag.swift`, `shelf.swift` — `⌃⌥C` Paste Queue floating deck with zero-Accessibility promised-data sequential `⌘V`.
- `layouts.swift` — a search that finds nothing is read again on the other keyboard layouts turned on («ghbdtn» finds «привет»); `Store.find`.
- `queue.swift`, `deck.swift`, `drag.swift`, `shelf.swift` — `⌃⌥C` Paste Queue floating deck with zero-Accessibility promised-data sequential `⌘V`. Its key with rows picked in the panel or the big window puts them in by their numbers (`App.queueKey`, `queueOrder` in `selection.swift`).
- `browser.swift`, `views.swift`, `settings.swift`, `keys.swift` — Finder-style big window (`⌘,`) and Settings pane.

## Build & Test

- `./build` — builds ad-hoc signed `Copia.app` (`-target arm64-apple-macos13.0`). Works with Xcode Command Line Tools alone (falls back to `iconutil` from `docs/icon.png`). Full Xcode is used for vector `Assets.car` (required when `SIGN_ID` is set).
- `./test` — off-screen tests: unit, capture, copy, links, link icons (renders too with `COPIA_RENDER=1`: they show on the screen). Unit tests alone: `$TMPDIR/copia-tests unit` after it. `./test general` writes to the general pasteboard; `./test vm` needs the author's test machine.

## Invariants

- **Privacy**: concealed password-manager items (`concealed = 1`) always stay concealed and `currentHostOnly` when copied back; CLI hides them unless `--include-concealed` is passed.
- **Network**: Sparkle's EdDSA-verified appcast and the link icon fetch of `icons.swift` (the site of a copied link gets a plain request for its page head and icon; public addresses only, never for a password manager's copy), nothing else; no telemetry, no analytics. Text in pictures is read on the Mac (Vision), never sent.
- **No new permission**: picture text is read only from picture bytes Copia already keeps; the files of a Finder copy are never opened.
- **UI**: English-only, Liquid Glass on macOS 26+, system accent colour, minimum big-window size worked out from its content (about 890 × 708 pt, less on a small screen) without scrollbars in Settings.
- **Customizing locally**: edit source, run `./build`, replace `/Applications/Copia.app` (your database in `~/.local/share/copia` stays intact).
