---
name: copia
description: "Lists, searches, inspects, and copies items from Copia's local macOS clipboard history via copia-cli or its SQLite store. Use when retrieving recently copied text, URLs, images, or files on a Mac with Copia installed, or customizing Copia."
license: MIT
compatibility: "Apple silicon Mac with Copia installed (brew install geragarazagh/tap/copia or /Applications/Copia.app)."
---

# Copia

Queries and re-copies items from Copia's local clipboard history (`~/.local/share/copia/copia.sqlite`) safely from the command line.

## Locate the CLI

Check in order; use the first that exits 0. Use `--help`, never `--version`, and read the app's version from its Info.plist before running its binary: Copia before 0.3 has no command line at all, so it takes every flag (`--help` and `--version` alike) as a plain start and opens its window instead of failing.

```sh
copia-cli --help
defaults read /Applications/Copia.app/Contents/Info CFBundleShortVersionString
/Applications/Copia.app/Contents/MacOS/Copia --help
```

`copia-cli` exists only in versions that have the command line, so it is safe to try first. Run the third line only if the second prints 0.3 or newer; if it prints an older version, tell the user once to update Copia (Check for Updates… in the Copia menu while its big window is open, or `brew upgrade --cask geragarazagh/tap/copia`) and stop. If none works, tell the user how to install it (`brew install geragarazagh/tap/copia`) and stop.

## Common tasks

1. **List recent clipboard items** (default 20; password-manager items are omitted by default):
   ```sh
   copia-cli list 15
   copia-cli list 10 --kind link --json
   copia-cli list 10 --kind image --json
   ```
   Valid kinds: `text`, `link`, `color`, `image`, `files`, `other`.
2. **Search clipboard history** (case-, diacritic-, and `ё`/`е`-insensitive; also the text read in copied pictures, where the matching line is printed and given as `found` in JSON):
   ```sh
   copia-cli search "error 502" --limit 10 --json
   ```
3. **Read one entry in full** (for images, returns the path to the stored PNG in `~/.local/share/copia/images/`; `--json` adds `pictureText`, the text read in its pictures):
   ```sh
   copia-cli get 42
   copia-cli get 42 --json
   ```
4. **Put one or several entries back onto the clipboard** (preserving Copia's one-write multi-paste order):
   ```sh
   copia-cli copy 42
   copia-cli copy 45 43 41 --plain
   ```
5. **Check status and every setting**:
   ```sh
   copia-cli status --json
   # databaseDamaged true: the history file is damaged and some entries cannot be read; nothing is cleaned out by age then. Tell the user.
   # databaseCopied: when Copia last copied the history beside itself (once a day, same folder, same rights; what is erased leaves it too).
   # databaseMended: a damaged history was put right from that copy then; what could not be read of the hours after the copy is gone.
   ```
6. **Everything else the window does** (`copia-cli --help` lists it): `paste ID...` into the app in front (Copia running and allowed in Accessibility; `allow-paste` asks for it), `delete`, `restore`, `erase ... --yes`, `edit ID TEXT`, `revert ID`, `show`, `window [PANE]`, `queue`, `key ...`, `position`, `order`, `keep`, `login`, `start`, `stop`, `update`. Destructive commands (`erase`, `delete --all`, a shorter `keep`) need `--yes`: ask the user first.

## Security rules

- Never pass `--include-concealed` unless the user explicitly asks to retrieve a password or concealed secret.
- Do not modify `~/.local/share/copia/copia.sqlite` directly; every change goes through `copia-cli`, which tells the running app.

## Rebuilding from source

Clone `https://github.com/geragarazagh/copia`, read `AGENTS.md`, edit Swift files, and run `./build` (requires only Xcode Command Line Tools for local ad-hoc builds).
