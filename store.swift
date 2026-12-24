// The history on disk: one plain SQLite database in WAL mode and two folders of content-addressed files, all in one
// removable folder (~/.local/share/copia). No SwiftData: it needs macOS 14, and Maccy's SwiftData store grew to 1.89 GB
// in 11 days from orphaned rows (issue #1496); here a representation row dies with its entry (ON DELETE CASCADE) and
// a file is removed once no row names it. Used from the main thread only.
import AppKit
import SQLite3
import UniformTypeIdentifiers

/// How long the history is kept: STT's scale (0.3, his decision 2026-11-12: one scale in all his apps, short to long,
/// Apple's words) without its «Don't Keep», which a clipboard history has no use for (his word 2026-11-14, Copia 0.6).
/// Raw values of 0.4-0.5 («30d», «1y», «forever») kept, so a stored choice stays as it was.
enum Keep: String, CaseIterable {
    case day1 = "1d", days7 = "7d", days30 = "30d", year1 = "1y", forever = "forever"
    var seconds: TimeInterval? {
        switch self {
        case .day1: 86400; case .days7: 7 * 86400; case .days30: 30 * 86400; case .year1: 365 * 86400; case .forever: nil
        }
    }
}

/// Recently Deleted keeps what was deleted for 30 days, as Notes, Photos and Voice Memos do.
let recentlyDeletedDays: TimeInterval = 30

/// Days Recently Deleted still keeps an entry before it goes for good; `days`: Store.deletedDays.
func daysLeftCount(_ e: Entry, days: TimeInterval, now: Date = Date()) -> Int {
    guard let d = e.deleted else { return 0 }
    return max(1, min(Int(days), Int(ceil((d.timeIntervalSince1970 + days * 86400 - now.timeIntervalSince1970) / 86400))))
}

final class Store {
    let dir: URL
    private var db: OpaquePointer?
    /// The highest id this process has seen. SQLite gives a freed highest id to the next row; pictures and Quick Look files
    /// are cached by id, so an erased entry's content showed up under the copy made after it.
    private var topID: Int64 = 0

    init(dir: URL) throws {
        self.dir = dir
        let fm = FileManager.default
        for sub in ["", "images", "blobs", "paste"] {
            try fm.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])   // a history holds passwords too
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)   // also when the folder was there
        let path = dir.appendingPathComponent("copia.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw StoreError(message: String(cString: sqlite3_errmsg(db)))
        }
        chmod(path, 0o600)
        // copia-cli writes the same database while the app runs: a writer waits for the other instead of failing. Before
        // every other statement: the WAL switch below already needs the lock (two CLI commands at once failed on it).
        try exec("PRAGMA busy_timeout = 3000")
        // auto_vacuum must be set before the first table exists; incremental, so a purge gives the space back
        // in small steps instead of rewriting the whole file (ClipBook's SQLiteHistoryStore does the same).
        try exec("PRAGMA auto_vacuum = INCREMENTAL")
        try exec("PRAGMA journal_mode = WAL")
        try exec("PRAGMA synchronous = NORMAL")
        try exec("PRAGMA foreign_keys = ON")
        try exec("PRAGMA journal_size_limit = 4194304")
        try exec("PRAGMA mmap_size = 67108864")
        try exec("""
            CREATE TABLE IF NOT EXISTS entries(
              id INTEGER PRIMARY KEY, copied REAL NOT NULL, app TEXT, kind TEXT NOT NULL, title TEXT NOT NULL,
              text TEXT NOT NULL, bytes INTEGER NOT NULL, count INTEGER NOT NULL, width INTEGER NOT NULL DEFAULT 0,
              height INTEGER NOT NULL DEFAULT 0, thumb TEXT, digest TEXT NOT NULL, deleted REAL,
              concealed INTEGER NOT NULL DEFAULT 0, url TEXT, picture TEXT);
            CREATE INDEX IF NOT EXISTS entries_digest ON entries(digest);
            CREATE INDEX IF NOT EXISTS entries_copied ON entries(copied);
            CREATE TABLE IF NOT EXISTS reps(
              entry INTEGER NOT NULL REFERENCES entries(id) ON DELETE CASCADE, item INTEGER NOT NULL,
              type TEXT NOT NULL, data BLOB, file TEXT, PRIMARY KEY(entry, item, type)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS originals(
              entry INTEGER NOT NULL REFERENCES entries(id) ON DELETE CASCADE, item INTEGER NOT NULL,
              type TEXT NOT NULL, data BLOB, file TEXT, PRIMARY KEY(entry, item, type)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS search_text(
              entry INTEGER PRIMARY KEY REFERENCES entries(id) ON DELETE CASCADE, folded BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS picture_text(
              entry INTEGER PRIMARY KEY REFERENCES entries(id) ON DELETE CASCADE, digest TEXT NOT NULL, text TEXT NOT NULL,
              folded BLOB NOT NULL);
            """)
        // Version 2 (2026-11-14): a link's own address and the page picture it carried (link.swift).
        if query("PRAGMA user_version", [], { int($0, 0) }).first ?? 0 < 2 {
            let cols = Set(query("PRAGMA table_info(entries)", [], { colText($0, 1) ?? "" }))
            for c in ["url", "picture"] where !cols.contains(c) { try exec("ALTER TABLE entries ADD COLUMN \(c) TEXT") }
            try exec("PRAGMA user_version = 2")
        }
        // Version 3 (0.5): the content key (contentKey in model.swift), filled for every entry already kept, and the
        // twins it finds merged into their newest copy, as a copy made today would be.
        if query("PRAGMA user_version", [], { int($0, 0) }).first ?? 0 < 3 {
            let cols = Set(query("PRAGMA table_info(entries)", [], { colText($0, 1) ?? "" }))
            if !cols.contains("ckey") { try exec("ALTER TABLE entries ADD COLUMN ckey TEXT") }
            try exec("CREATE INDEX IF NOT EXISTS entries_ckey ON entries(ckey)")
            try renew {
                for id in query("SELECT id FROM entries", [], { int($0, 0) }) {
                    let k = contentKey(reps(id)) { self.data($0) }
                    run("UPDATE entries SET ckey = ? WHERE id = ?", [k, id])
                }
                mergeTwins()
                run("PRAGMA user_version = 3")
            }
        }
        // Version 4 (2026-11-28): character counts on entries and folded search blobs in search_text so list views
        // never hold full texts or folded buffers in RAM.
        if query("PRAGMA user_version", [], { int($0, 0) }).first ?? 0 < 4 {
            let cols = Set(query("PRAGMA table_info(entries)", [], { colText($0, 1) ?? "" }))
            if !cols.contains("chars") { try exec("ALTER TABLE entries ADD COLUMN chars INTEGER NOT NULL DEFAULT 0") }
            try renew {
                for e in entries(where: "1 = 1", [], includeText: true) {
                    let ch = e.text.count
                    run("UPDATE entries SET chars = ? WHERE id = ?", [ch, e.id])
                    run("INSERT OR REPLACE INTO search_text(entry, folded) VALUES (?, ?)",
                        [e.id, Data(fold(e.searchable(shownTitle(e))))])
                }
                run("PRAGMA user_version = 4")
            }
        }
        // Version 5 (2026-12-22): a titled link's key holds its address too (contentKey), so kept ones take the new key.
        if query("PRAGMA user_version", [], { int($0, 0) }).first ?? 0 < 5 {
            try renew {
                for (id, url) in query("SELECT id, url FROM entries WHERE kind = 'link' AND url IS NOT NULL", [], { (int($0, 0), colText($0, 1) ?? "") }) {
                    guard let k = contentKey(reps(id), data: { self.data($0) }) else { continue }
                    run("UPDATE entries SET ckey = ? WHERE id = ?", [linkKey(k, url), id])
                }
                run("PRAGMA user_version = 5")
            }
        }
        // Version 6 (2026-12-22): copies 1Password marked its own way are concealed, and a table or a note kept with its
        // picture is called by its words: those kept before have it too.
        if query("PRAGMA user_version", [], { int($0, 0) }).first ?? 0 < 6 {
            try renew {
                for m in concealedMarkers { run("UPDATE entries SET concealed = 1 WHERE id IN (SELECT entry FROM reps WHERE type = ?)", [m]) }
                for e in entries(where: "kind = 'image' AND chars > 0", [], includeText: true) {
                    let title = shownTitle(e)
                    guard title != e.title else { continue }
                    run("UPDATE entries SET title = ? WHERE id = ?", [title, e.id])
                    run("INSERT OR REPLACE INTO search_text(entry, folded) VALUES (?, ?)", [e.id, Data(fold(e.searchable(title)))])
                }
                run("PRAGMA user_version = 6")
            }
        }
        // Version 7 (2026-12-24): the page a text or a picture was copied from is no part of its key (prepare); the twins that
        // made become one, as a copy made today would be.
        if query("PRAGMA user_version", [], { int($0, 0) }).first ?? 0 < 7 {
            try renew {
                let paged = query("SELECT DISTINCT substr(ckey, 1, instr(ckey, '|') - 1) FROM entries WHERE kind IN ('text', 'image') AND instr(ckey, '|') > 0", [], { colText($0, 0) ?? "" })
                run("UPDATE entries SET ckey = substr(ckey, 1, instr(ckey, '|') - 1) WHERE kind IN ('text', 'image') AND instr(ckey, '|') > 0")
                mergeTwins(among: Set(paged))
                // What was deleted before this version was promised its 30 days, whatever Keep History says (deletedDays).
                setSetting("deleted.follows", String(Date().timeIntervalSince1970))
                run("PRAGMA user_version = 7")
            }
        }
        topID = query("SELECT MAX(id) FROM entries", [], { int($0, 0) }).first ?? 0
        // Files made of an entry erased in an earlier run still stand in paste/ under its id, open in another app maybe: given
        // to a new copy, that id would have what is saved there written over it (openwith.swift).
        for f in (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("paste").path)) ?? [] { topID = max(topID, OpenWith.owner(dir.appendingPathComponent("paste/" + f)) ?? 0, Int64(f.prefix { $0 != "_" }) ?? 0) }
    }

    /// The database file is damaged: SQLite then gives fewer rows and no word of it, and the history just looked shorter. Told in
    /// both windows and `copia-cli status`; nothing is cleaned out by age meanwhile, so that what can be saved still is there.
    private(set) var damaged = false { didSet { if damaged && !oldValue { onDamage() } } }
    var onDamage: () -> Void = {}
    static let damageNote = L("The history file is damaged: some copies cannot be read")
    func setDamaged() { damaged = true }

    /// Whether the database file reads whole; on a connection of its own, for any thread (140 MB: 0.07 s). Only SQLite's word that
    /// it is damaged counts, not a lock or a file that is not there.
    static func isDamaged(in dir: URL) -> Bool {
        var ro: OpaquePointer?, s: OpaquePointer?
        defer { sqlite3_finalize(s); sqlite3_close_v2(ro) }
        guard sqlite3_open_v2(dir.appendingPathComponent("copia.sqlite").path, &ro, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return false }
        sqlite3_busy_timeout(ro, 3000)
        guard sqlite3_prepare_v2(ro, "PRAGMA quick_check(1)", -1, &s, nil) == SQLITE_OK else { return broken(sqlite3_errcode(ro)) }
        let rc = sqlite3_step(s)
        return rc == SQLITE_ROW ? s.flatMap { colText($0, 0) } != "ok" : broken(rc)
    }
    private static func broken(_ rc: Int32) -> Bool { rc & 0xff == SQLITE_CORRUPT || rc & 0xff == SQLITE_NOTADB }

    /// Whether the clock can be trusted to clean by age: one gone forward (a wrong date, a flat battery) took the whole history
    /// for old and removed it for good. When more than three days have gone by since the last cleaning, the next waits a day,
    /// in which a wrong clock is mostly set right. After a holiday that is a day more in the history, no less.
    func clockSettled(now: Date = Date()) -> Bool {
        let t = now.timeIntervalSince1970
        defer { setSetting("clock", String(t)) }
        // Before the first cleaning of this version: since the newest copy.
        let last = setting("clock").flatMap(Double.init) ?? query("SELECT MAX(copied) FROM entries", [], { sqlite3_column_double($0, 0) }).first.flatMap { $0 > 0 ? $0 : nil }
        // While one wait is on, only a gap of more than a month starts another: a Copia opened once in ten days was never cleaned.
        let gap = last.map { t - $0 } ?? 0, pending = setting("clock.jumped").flatMap(Double.init)
        guard let jumped = pending, gap <= 31 * 86400 else {
            guard gap > 3 * 86400 else { return true }
            setSetting("clock.jumped", String(t))
            return false
        }
        if t >= jumped, t - jumped < 86400 { return false }
        removeSetting("clock.jumped")
        return true
    }

    /// Entries with the same content key become one: the newest copy stays (a live one before one in Recently
    /// Deleted), with the latest date of the group; the rest are removed.
    /// `among`: only these keys. One edited until it reads like another is a thing of its own: it stays, with its original.
    private func mergeTwins(among: Set<String>? = nil) {
        let groups = query("SELECT ckey FROM entries WHERE ckey IS NOT NULL GROUP BY ckey HAVING COUNT(*) > 1", [], { colText($0, 0) ?? "" })
        for k in groups where among?.contains(k) ?? true {
            let rows = query("SELECT id, copied FROM entries WHERE ckey = ? AND id NOT IN (SELECT entry FROM originals) ORDER BY deleted IS NOT NULL, copied DESC, id DESC", [k],
                             { (int($0, 0), sqlite3_column_double($0, 1)) })
            guard let keep = rows.first else { continue }
            let latest = rows.map(\.1).max() ?? keep.1
            run("UPDATE entries SET copied = ? WHERE id = ?", [latest, keep.0])
            // One of them came from a password manager: the one left is marked as such.
            run("UPDATE entries SET concealed = (SELECT MAX(concealed) FROM entries WHERE ckey = ?) WHERE id = ?", [k, keep.0])
            for r in rows.dropFirst() { run("DELETE FROM entries WHERE id = ?", [r.0]) }
        }
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: entries

    /// Adds a copy, or, when the same thing is already there (the same content key, else the same digest), moves that
    /// entry to now: copying a thing again, from anywhere, brings it to the top instead of making a twin, and brings it
    /// back from Recently Deleted. The new copy's types replace the old ones (it is what the clipboard holds now: the
    /// same text copied from Safari after Notes comes back with Safari's rich text); an edit's original stays.
    @discardableResult
    func add(_ e: Entry, _ items: [[Rep]]) -> Int64 {
        let row = { (s: OpaquePointer) in (int(s, 0), colText(s, 1) ?? "", colText(s, 2) ?? "") }
        let found = e.key.flatMap { k in query("SELECT id, digest, kind FROM entries WHERE ckey = ? ORDER BY copied DESC LIMIT 1", [k], row).first }
            ?? query("SELECT id, digest, kind FROM entries WHERE digest = ? ORDER BY copied DESC LIMIT 1", [e.digest], row).first
        let ch = e.charCount
        let folded = Data(fold(e.searchable(shownTitle(e))))
        if let (id, digest, kind) = found {
            guard begin() else { return 0 }
            run("UPDATE entries SET copied = ?, app = COALESCE(?, app), deleted = NULL WHERE id = ?",
                [e.copied.timeIntervalSince1970, e.app, id])
            // The same bytes read anew by a newer Copia may be another kind (a bare address an older one kept as text
            // is a link now): copied again, it takes what it is today.
            if digest != e.digest || kind != e.kind.rawValue {
                // A link copied again without pictures keeps those it had (an icon fetched for it, icons.swift).
                let keep = kind == Kind.link.rawValue && e.kind == .link
                let thumb = keep ? "COALESCE(?, thumb)" : "?", picture = keep ? "COALESCE(?, picture)" : "?"
                run("DELETE FROM reps WHERE entry = ?", [id])
                run("DELETE FROM picture_text WHERE entry = ?", [id])   // other pictures now: read again
                insertReps(id, items)
                run("""
                    UPDATE entries SET kind = ?, title = ?, text = ?, bytes = ?, count = ?, width = ?, height = ?, thumb = \(thumb),
                    digest = ?, concealed = MAX(concealed, ?), url = ?, picture = \(picture), ckey = ?, chars = ? WHERE id = ?
                    """, [e.kind.rawValue, e.title, e.text, e.bytes, e.count, e.width, e.height, e.thumb, e.digest,
                          e.concealed ? 1 : 0, e.url, e.picture, e.key, ch, id])
                run("INSERT OR REPLACE INTO search_text(entry, folded) VALUES (?, ?)", [id, folded])
            }
            return commit() ? id : 0
        }
        guard begin() else { return 0 }
        // A failed insert (busy past the timeout, a text past SQLite's length limit) leaves last_insert_rowid at an
        // older row: the search text and the types below would overwrite that entry's. 0 is no entry.
        guard run("""
            INSERT INTO entries(id, copied, app, kind, title, text, bytes, count, width, height, thumb, digest, concealed, url, picture, ckey, chars)
            VALUES (MAX(?, COALESCE((SELECT MAX(id) FROM entries), 0)) + 1,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [topID, e.copied.timeIntervalSince1970, e.app, e.kind.rawValue, e.title, e.text, e.bytes, e.count, e.width,
                  e.height, e.thumb, e.digest, e.concealed ? 1 : 0, e.url, e.picture, e.key, ch]) else { run("ROLLBACK"); return 0 }
        let id = sqlite3_last_insert_rowid(db)
        run("INSERT OR REPLACE INTO search_text(entry, folded) VALUES (?, ?)", [id, folded])
        insertReps(id, items)
        guard commit() else { return 0 }
        topID = max(topID, id)
        return id
    }

    /// IMMEDIATE: the write lock is taken here, where busy_timeout waits for the other program. A plain BEGIN that reads
    /// first and writes later fails at once when copia-cli wrote in between, and an edit was lost without a word.
    private func begin() -> Bool {
        failed = false
        return run("BEGIN IMMEDIATE")
    }

    /// A full disk shows at COMMIT, not at the statements before it: what was not written is no entry. A statement that
    /// failed before it takes the rest with it, or a copy could keep a new title over old data.
    private func commit() -> Bool {
        if !failed, run("COMMIT") { return true }
        run("ROLLBACK")
        return false
    }
    private var failed = false   // a statement of the open transaction did not go through

    /// A new version of the kept history, all of it or none: a statement refused by a full disk left the rest committed under the
    /// new version, and it was never tried again. The app says why it cannot open (main.swift); the next start tries anew.
    private func renew(_ statements: () -> Void) throws {
        guard change(statements) else { throw StoreError(message: "The history could not be brought up to date: \(String(cString: sqlite3_errmsg(db)))") }
    }

    /// Several statements as one change; true when all of it is in the database.
    @discardableResult
    private func change(_ statements: () -> Void) -> Bool {
        guard begin() else { return false }
        statements()
        return commit()
    }

    private func insertReps(_ id: Int64, _ items: [[Rep]]) {
        for (i, reps) in items.enumerated() {
            for r in reps { run("INSERT OR REPLACE INTO reps(entry, item, type, data, file) VALUES (?,?,?,?,?)", [id, i, r.type, r.data, r.file]) }
        }
    }

    /// Used: copied back from Copia (⌘C, a double click, Return, Copy as Plain Text, a drag out). The entries move to
    /// the top with the time of use, as a copy made anywhere else does; among themselves they keep the order they had,
    /// so ⌘A ⌘C lifts the whole list without shuffling it.
    func touch(_ ids: [Int64], now: Date = Date()) {
        guard !ids.isEmpty else { return }
        let list = ids.map { "\($0)" }.joined(separator: ",")
        let old = query("SELECT id FROM entries WHERE id IN (\(list)) ORDER BY copied ASC, id ASC", [], { int($0, 0) })
        change {
            for (i, id) in old.enumerated() {
                // A millisecond apart: the newest keeps the top, and «now» is still now to a person.
                run("UPDATE entries SET copied = ? WHERE id = ?", [now.timeIntervalSince1970 - Double(old.count - 1 - i) * 0.001, id])
            }
        }
    }

    /// Newest first. Lightweight metadata: texts larger than Entry.inlineTextLimit stay on disk until needed.
    func entries(deleted: Bool = false) -> [Entry] {
        entries(where: "deleted IS \(deleted ? "NOT NULL" : "NULL")", [], includeText: false)
    }

    /// Count of active or deleted entries without loading rows.
    func count(deleted: Bool = false) -> Int {
        query("SELECT COUNT(*) FROM entries WHERE deleted IS \(deleted ? "NOT NULL" : "NULL")", [], { int($0, 0) }).first.map(Int.init) ?? 0
    }

    /// One entry, deleted or not (with its full text loaded).
    func entry(_ id: Int64) -> Entry? { entries(where: "id = ?", [id], includeText: true).first }

    /// Full plain text of one entry, read on demand from SQLite.
    func text(_ id: Int64) -> String {
        query("SELECT text FROM entries WHERE id = ?", [id], { colText($0, 0) ?? "" }).first ?? ""
    }

    /// First `limit` characters of an entry's text (for thumbnails and deck cards without loading megabytes).
    func textPrefix(_ id: Int64, limit: Int) -> String {
        query("SELECT substr(text, 1, ?) FROM entries WHERE id = ?", [limit, id], { colText($0, 0) ?? "" }).first ?? ""
    }

    /// Case-, diacritic-, width- and ё/е-insensitive substring search in SQLite over `search_text`, keeping RAM flat.
    func search(_ rawQuery: String, deleted: Bool = false) -> Set<Int64> {
        searchWithPictures(rawQuery).hits
    }

    /// The search's hits, and among them those found by their pictures' text alone (their rows show the picture's
    /// line in place of the title). One pass over each table: a third over both cost a frame with 1 000 pictures.
    func searchWithPictures(_ rawQuery: String) -> (hits: Set<Int64>, byPicture: Set<Int64>) {
        let q = Data(fold(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)))
        guard !q.isEmpty else { return ([], []) }
        let text = Set(query("SELECT entry FROM search_text WHERE instr(folded, ?) > 0", [q], { int($0, 0) }))
        let pictures = Set(pictureHits(q)).subtracting(text)
        return (text.union(pictures), pictures)
    }

    /// The first line of an entry's text that holds the query; nil when none does. The folded text finds it, after its own
    /// first line, which is the title (Entry.searchable): folding keeps every line break, so the breaks before the match
    /// count the lines in the text as copied, and a long text is never folded or searched again for a row.
    func foundTextLine(_ id: Int64, _ rawQuery: String) -> String? {
        let q = Data(fold(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)))
        guard !q.isEmpty, let head = query("""
            SELECT substr(t, 1, instr(t, ?)) FROM (SELECT substr(folded, instr(folded, x'0A') + 1) AS t FROM search_text WHERE entry = ?)
            WHERE instr(t, ?) > 0
            """, [q, id, q], { blob($0, 0) ?? Data() }).first else { return nil }
        let breaks = head.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        let t = text(id).utf8
        var from = t.startIndex
        for _ in 0..<breaks {
            guard let i = t[from...].firstIndex(of: 10) else { return nil }
            from = t.index(after: i)
        }
        let line = t[from..<(t[from...].firstIndex(of: 10) ?? t.endIndex)]
        // One line of 64 KB is data, not writing: cutting it to the match would hold the row's drawing.
        return line.count <= 64 * 1024 ? String(line) : nil
    }

    /// The two windows' search: what was typed, or, when nothing holds it, the first of its `readings` on the other keyboard
    /// layouts that something does (layouts.swift); `query` is the one that found, for marking the match. `among`: the entries
    /// the window lists: a match in Recently Deleted alone kept the other layouts from being tried, and the list stood empty.
    func find(_ typed: String, among: Set<Int64>? = nil, readings: (String) -> [String]) -> (query: String, hits: Set<Int64>, byPicture: Set<Int64>) {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        func seen(_ hits: Set<Int64>) -> Bool { among.map { !hits.isDisjoint(with: $0) } ?? !hits.isEmpty }
        let (hits, byPicture) = searchWithPictures(q)
        if q.isEmpty || seen(hits) { return (q, hits, byPicture) }
        for t in readings(q) {
            let (hits, byPicture) = searchWithPictures(t)
            if seen(hits) { return (t, hits, byPicture) }
        }
        return (q, [], [])
    }

    // MARK: text in pictures (picturetext.swift)

    /// Entries whose pictures' text holds the folded query, read for the entry's present content only.
    private func pictureHits(_ q: Data) -> [Int64] {
        query("""
            SELECT p.entry FROM picture_text p JOIN entries e ON e.id = p.entry AND e.digest = p.digest
            WHERE instr(p.folded, ?) > 0
            """, [q], { int($0, 0) })
    }

    /// The text read in an entry's pictures; nil when they have not been read (or the entry holds none).
    func pictureText(_ id: Int64) -> String? {
        query("SELECT p.text FROM picture_text p JOIN entries e ON e.id = p.entry AND e.digest = p.digest WHERE p.entry = ?",
              [id], { colText($0, 0) ?? "" }).first
    }

    /// Entries with pictures whose present content has not been read yet, newest first.
    func picturesToRead(limit: Int, skipping: Set<Int64> = []) -> [Int64] {
        let skip = skipping.isEmpty ? "" : "AND id NOT IN (\(skipping.map { "\($0)" }.joined(separator: ",")))"
        return query("""
            SELECT id FROM entries e WHERE deleted IS NULL AND kind IN ('image', 'files') \(skip)
            AND NOT EXISTS (SELECT 1 FROM picture_text p WHERE p.entry = e.id AND p.digest = e.digest)
            ORDER BY copied DESC, id DESC LIMIT ?
            """, [limit], { int($0, 0) })
    }

    /// Whether this entry still has pictures to read (gone, deleted or read already: no).
    func needsPictureText(_ id: Int64) -> Bool {
        !query("""
            SELECT 1 FROM entries e WHERE id = ? AND deleted IS NULL AND kind IN ('image', 'files')
            AND NOT EXISTS (SELECT 1 FROM picture_text p WHERE p.entry = e.id AND p.digest = e.digest)
            """, [id], { _ in 1 }).isEmpty
    }

    /// The pictures of an entry as kept, in item order, with the digest of the content they belong to: a copied
    /// picture's PNG; in a copy of files, only a file's own picture that came with it as image data (Pixlift's screenshots
    /// and recordings' frames carry it): the files themselves are never opened, so no folder permission is ever asked.
    func pictureSources(_ id: Int64) -> (digest: String, pictures: [Rep])? {
        guard let e = entries(where: "id = ?", [id], includeText: false).first else { return nil }
        // Finder's copy of a file carries the file's icon as picture data (model.swift, prepare), not the picture.
        if e.kind == .files && e.app == "com.apple.finder" { return (e.digest, []) }
        let png = NSPasteboard.PasteboardType.png.rawValue, furl = NSPasteboard.PasteboardType.fileURL.rawValue
        let tiff = NSPasteboard.PasteboardType.tiff.rawValue
        var out: [Rep] = []
        for item in reps(id) {
            // A picture item's TIFF is kept as PNG (model.swift, prepare); beside a file it stays as the app gave it.
            guard let pic = item.first(where: { $0.type == png }) ?? item.first(where: { $0.type == tiff }) else { continue }
            if e.kind == .files {
                guard let u = item.first(where: { $0.type == furl }).flatMap(data).flatMap({ String(data: $0, encoding: .utf8) })
                        .flatMap(URL.init(string:)),
                      let t = UTType(filenameExtension: u.pathExtension), t.conforms(to: .image) else { continue }
            }
            out.append(pic)
        }
        return (e.digest, out)
    }

    /// Keeps what was read in an entry's pictures ("" for none), only while the entry still holds that content.
    @discardableResult
    func setPictureText(_ id: Int64, digest: String, text: String) -> Bool {
        run("""
            INSERT OR REPLACE INTO picture_text(entry, digest, text, folded)
            SELECT id, ?, ?, ? FROM entries WHERE id = ? AND digest = ?
            """, [digest, text, Data(fold(text)), id, digest])
    }

    /// Read-only off-main-thread batch text fetch (used by TextStats.prepare so WAL readers never contend with writes).
    static func readTexts(_ ids: [Int64], in dir: URL) -> [Int64: String] {
        guard !ids.isEmpty else { return [:] }
        let path = dir.appendingPathComponent("copia.sqlite").path
        var ro: OpaquePointer?
        guard sqlite3_open_v2(path, &ro, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            if let ro { sqlite3_close_v2(ro) }
            return [:]
        }
        defer { sqlite3_close_v2(ro) }
        sqlite3_busy_timeout(ro, 3000)
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(ro, "SELECT text FROM entries WHERE id = ?", -1, &s, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(s) }
        var out: [Int64: String] = [:]
        for id in ids {
            sqlite3_reset(s)
            sqlite3_bind_int64(s, 1, id)
            if sqlite3_step(s) == SQLITE_ROW, let s, let t = colText(s, 0) { out[id] = t }
        }
        return out
    }

    private func entries(where w: String, _ args: [Any?], includeText: Bool) -> [Entry] {
        // A link that is its own address (no url) keeps it whatever its length: without it the row, the drag and Open in
        // Browser had the page's title for an address.
        let textExpr = includeText ? "text"
            : "CASE WHEN (kind = 'files' AND count <= 5000) OR (kind != 'files' AND bytes <= \(Entry.inlineTextLimit)) OR (kind = 'link' AND url IS NULL) THEN text ELSE '' END"
        return query("""
            SELECT id, copied, app, kind, title, \(textExpr), bytes, count, width, height, thumb, digest, deleted, concealed, url, picture, ckey, chars
            FROM entries WHERE \(w) ORDER BY copied DESC, id DESC
            """, args) { s in
            Entry(id: int(s, 0), copied: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)), app: colText(s, 2),
                  kind: Kind(rawValue: colText(s, 3) ?? "") ?? .other, title: colText(s, 4) ?? "", text: colText(s, 5) ?? "",
                  bytes: Int(int(s, 6)), chars: Int(int(s, 17)), count: Int(int(s, 7)), width: Int(int(s, 8)), height: Int(int(s, 9)),
                  thumb: colText(s, 10), digest: colText(s, 11) ?? "",
                  deleted: sqlite3_column_type(s, 12) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, 12)),
                  concealed: int(s, 13) != 0, url: colText(s, 14), picture: colText(s, 15), key: colText(s, 16))
        }
    }

    /// The items of an entry in their order, each with its types.
    func reps(_ id: Int64) -> [[Rep]] {
        var out: [[Rep]] = []
        for (i, r) in query("SELECT item, type, data, file FROM reps WHERE entry = ? ORDER BY item, type", [id], { s in
            (Int(int(s, 0)), Rep(type: colText(s, 1) ?? "", data: blob(s, 2), file: colText(s, 3)))
        }) {
            while out.count <= i { out.append([]) }
            out[i].append(r)
        }
        return out
    }

    /// The bytes of a representation, from the database or from its file.
    func data(_ r: Rep) -> Data? {
        if let d = r.data { return d }
        return r.file.flatMap { try? Data(contentsOf: dir.appendingPathComponent($0)) }
    }

    /// Into Recently Deleted (deletedDays); nothing is removed from disk yet, so ⌘Z only clears the date.
    @discardableResult
    func delete(_ ids: [Int64], at date: Date = Date()) -> Bool {
        let ok = change { for id in ids { run("UPDATE entries SET deleted = ? WHERE id = ?", [date.timeIntervalSince1970, id]) } }
        if ok { removed?(ids) }
        return ok
    }

    /// Entries just deleted (the app takes them out of the paste queue).
    var removed: (([Int64]) -> Void)?

    /// An entry's content was edited or put back as it was copied (the paste queue may hold it).
    var edited: ((Int64) -> Void)?
    private func changeContent(_ id: Int64, _ statements: () -> Void) -> Bool {
        let ok = change(statements)
        if ok { edited?(id) }
        return ok
    }

    /// Entries just put back from Recently Deleted (the app reads their pictures if they were never read).
    var restored: (([Int64]) -> Void)?

    @discardableResult
    func undelete(_ ids: [Int64]) -> Bool {
        // One older than the keep period would go at the next purge, within the hour: it counts as copied now.
        let now = Date().timeIntervalSince1970, oldest = keep.seconds.map { now - $0 } ?? 0
        guard change({
            for id in ids {
                run("UPDATE entries SET deleted = NULL, copied = CASE WHEN copied < ? THEN ? ELSE copied END WHERE id = ?", [oldest, now, id])
            }
        }) else { return false }
        restored?(ids)
        return true
    }

    /// Removes for good what Recently Deleted has kept 30 days and what of the history is older than the keep-history
    /// setting (a deleted entry counts from its deletion, whatever its age: that is what its label says), then every image or blob file no row names any more. Run at launch and every hour.
    /// True when entries went, which a window on screen still shows.
    @discardableResult
    func purge(now: Date = Date()) -> Bool {
        guard !damaged else { return false }
        let t = now.timeIntervalSince1970
        let before = sqlite3_total_changes(db)
        // What goes with time goes as thoroughly as by hand (erase): the words stayed in the file's free pages.
        run("PRAGMA secure_delete = ON")
        defer {
            run("PRAGMA incremental_vacuum")
            run("PRAGMA secure_delete = FAST")
            if sqlite3_total_changes(db) != before { run("PRAGMA wal_checkpoint(TRUNCATE)") }
        }
        run("DELETE FROM entries WHERE deleted IS NOT NULL AND deleted < ?", [t - recentlyDeletedDays * 86400])
        // A setting that could not be read is not «30 days»: nothing goes by it.
        guard let kept = queryAll("SELECT value FROM settings WHERE key = 'keep'", [], { colText($0, 0) }) else { return sqlite3_total_changes(db) != before }
        // Nor is a period this version does not know (a newer Copia's).
        if !kept.isEmpty, kept[0].flatMap(Keep.init) == nil { return sqlite3_total_changes(db) != before }
        if let s = (kept.first.flatMap { $0.flatMap(Keep.init) } ?? .days30).seconds {
            run("DELETE FROM entries WHERE deleted IS NULL AND copied < ?", [t - s])
            run("DELETE FROM entries WHERE deleted IS NOT NULL AND deleted < ? AND deleted >= ?", [t - s, deletedFollows])   // deletedDays
        }
        let went = sqlite3_total_changes(db) != before
        cleanFiles(now: now)
        return went
    }

    /// Every image or blob file no row names any more. After Delete Immediately and a shorter Keep History this alone: they asked
    /// about what they delete, and cleaning by age there passed over the clock's guard (clockSettled).
    func cleanFiles(now: Date = Date()) {
        guard !damaged else { return }
        // A link's icon (thumb) and page picture are files no representation names: the entry itself does.
        // Read whole or not at all: after a damaged page the names behind it would be missing here and their files deleted.
        guard let names = queryAll("""
            SELECT file FROM reps WHERE file IS NOT NULL UNION SELECT file FROM originals WHERE file IS NOT NULL
            UNION SELECT thumb FROM entries WHERE thumb IS NOT NULL UNION SELECT picture FROM entries WHERE picture IS NOT NULL
            """, [], { colText($0, 0) ?? "" }) else { return }
        let used = Set(names)
        let fm = FileManager.default
        for sub in ["images", "blobs"] {
            for f in (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent(sub).path)) ?? [] where !used.contains(sub + "/" + f) {
                // A file written in the last ten minutes may belong to a copy still on its way into the database
                // (files are written off the main thread, rows on it).
                let u = dir.appendingPathComponent(sub).appendingPathComponent(f)
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if now.timeIntervalSince(m) > 600 { try? fm.removeItem(at: u) }
            }
        }
    }

    /// Removes for good (Recently Deleted's «Delete Immediately…»): the rows, their pictures and long texts that no other
    /// row names, the files made of them to paste or open (paste/, but for one somebody wrote in), and the bytes
    /// themselves, overwritten in the database and gone from its journal. Only from Recently Deleted: one copied again
    /// while the question stood on screen is a live entry again and stays.
    @discardableResult
    func erase(_ ids: [Int64]) -> Bool {
        guard !ids.isEmpty else { return true }
        let list = ids.map { "\($0)" }.joined(separator: ",")
        let named = """
            SELECT file FROM reps WHERE file IS NOT NULL AND entry IN (\(list)) UNION SELECT file FROM originals WHERE file IS NOT NULL AND entry IN (\(list))
            UNION SELECT thumb FROM entries WHERE thumb IS NOT NULL AND id IN (\(list)) UNION SELECT picture FROM entries WHERE picture IS NOT NULL AND id IN (\(list))
            """
        let files = query(named, [], { colText($0, 0) ?? "" }).filter { $0.hasPrefix("images/") || $0.hasPrefix("blobs/") }
        run("PRAGMA secure_delete = ON")
        defer { run("PRAGMA secure_delete = FAST") }
        guard change({ run("DELETE FROM entries WHERE deleted IS NOT NULL AND id IN (\(list))") }) else { return false }
        for f in files {
            // Nil: could not be read, and then the file stays for the purge.
            let users = queryAll("""
                SELECT 1 FROM reps WHERE file = ? UNION ALL SELECT 1 FROM originals WHERE file = ? UNION ALL
                SELECT 1 FROM entries WHERE thumb = ? OR picture = ? LIMIT 1
                """, [f, f, f, f], { _ in 1 })
            if users?.isEmpty == true { try? FileManager.default.removeItem(at: dir.appendingPathComponent(f)) }
        }
        Copia.cleanPasteFolder(self, of: ids)
        run("PRAGMA wal_checkpoint(TRUNCATE)")
        return true
    }

    /// What a shorter keep period lets go, after the question that says «immediately»: as thoroughly as Delete Immediately.
    func eraseOlder(than k: Keep, now: Date = Date()) {
        guard !damaged, let s = k.seconds else { return }
        let t = now.timeIntervalSince1970 - s
        let ids = query("SELECT id FROM entries WHERE COALESCE(deleted, copied) < ?", [t], { int($0, 0) })
        if !ids.isEmpty, delete(ids, at: now) { erase(ids) }
    }

    /// A link's icon fetched after the copy (icons.swift): taken only while the entry is still a link with none, so a
    /// newer copy's own icon is never replaced. True when the entry took it.
    func setIcon(_ id: Int64, _ file: String) -> Bool {
        run("UPDATE entries SET thumb = ? WHERE id = ? AND kind = 'link' AND thumb IS NULL", [file, id])
        return sqlite3_changes(db) > 0
    }

    // MARK: editing (the Space preview)

    /// An edited text replaces the entry's first item: RTF when it carries styling, always the plain text. The copy
    /// as it was is kept once, the first time, so «Revert to Original» can bring it back (ClipBook's Restore). The
    /// entry stays where it was in the list; its title, text, size and digest follow the new content.
    @discardableResult
    func edit(_ id: Int64, plain: String, rtf: Data?, rtfd: Data? = nil) -> Bool {
        guard let old = entry(id) else { return false }
        return changeContent(id) {
            if !hasOriginal(id) { run("INSERT INTO originals SELECT entry, item, type, data, file FROM reps WHERE entry = ?", [id]) }
            // The preview shows every text of a copy made of several, and what it saves is all of it.
            run("DELETE FROM reps WHERE entry = ?", [id])
            var reps = [Rep(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(plain.utf8))]
            if let rtf { reps.append(Rep(type: NSPasteboard.PasteboardType.rtf.rawValue, data: rtf)) }
            if let rtfd { reps.append(Rep(type: "com.apple.flat-rtfd", data: rtfd)) }
            for r in reps { run("INSERT INTO reps(entry, item, type, data, file) VALUES (?,?,?,?,?)", [id, 0, r.type, r.data, nil]) }
            refresh(id, from: self.reps(id), old: old)
        }
    }

    /// A picture written in with Open With takes the place of the one copied, kept once as an edited text's original is.
    func editPicture(_ id: Int64, item: Int, png: Data) -> Bool {
        guard let old = entry(id) else { return false }
        let name = "images/" + sha(png) + ".png", u = dir.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: u.path) || writeFile(png, to: u) else { return false }
        return changeContent(id) {
            if !hasOriginal(id) { run("INSERT INTO originals SELECT entry, item, type, data, file FROM reps WHERE entry = ?", [id]) }
            // Its picture alone: words copied beside the old one may no longer be what it shows.
            run("DELETE FROM reps WHERE entry = ? AND item = ?", [id, item])
            run("INSERT INTO reps(entry, item, type, data, file) VALUES (?,?,?,NULL,?)", [id, item, NSPasteboard.PasteboardType.png.rawValue, name])
            refresh(id, from: self.reps(id), old: old)
        }
    }

    func hasOriginal(_ id: Int64) -> Bool {
        !query("SELECT 1 FROM originals WHERE entry = ? LIMIT 1", [id], { _ in 1 }).isEmpty
    }

    /// Puts the copy back as it was copied.
    @discardableResult
    func revert(_ id: Int64) -> Bool {
        guard hasOriginal(id), let old = entry(id) else { return false }
        return changeContent(id) {
            run("DELETE FROM reps WHERE entry = ?", [id])
            run("INSERT INTO reps SELECT entry, item, type, data, file FROM originals WHERE entry = ?", [id])
            run("DELETE FROM originals WHERE entry = ?", [id])
            refresh(id, from: self.reps(id), old: old)
        }
    }

    /// The display fields of an entry made again from its items, through the same path a copy takes.
    private func refresh(_ id: Int64, from items: [[Rep]], old: Entry) {
        let loaded = items.map { $0.map { Rep(type: $0.type, data: data($0)) } }
        guard var (e, _) = prepare(Snapshot(items: loaded, source: old.app, concealed: old.concealed), dir: dir) else { failed = true; return }
        // An edited text has lost the browser's types, not the page it came from.
        if e.kind == .text || e.kind == .image, e.url == nil { e.url = old.page }
        run("UPDATE entries SET kind = ?, title = ?, text = ?, bytes = ?, digest = ?, url = ?, picture = ?, ckey = ?, chars = ? WHERE id = ?",
            [e.kind.rawValue, e.title, e.text, e.bytes, e.digest, e.url, e.picture, e.key, e.charCount, id])
        run("INSERT OR REPLACE INTO search_text(entry, folded) VALUES (?, ?)", [id, Data(fold(e.searchable(shownTitle(e))))])
        if e.kind == .link { run("UPDATE entries SET thumb = ? WHERE id = ?", [e.thumb, id]) }
        if e.kind == .image { run("UPDATE entries SET thumb = ?, width = ?, height = ? WHERE id = ?", [e.thumb, e.width, e.height, id]) }
    }

    // MARK: settings

    /// How long Recently Deleted keeps an entry: 30 days, but no longer than the history itself. With Keep History at 1 Day
    /// what a person deleted by hand stayed thirty times longer than what they had left alone.
    func deletedDays(_ e: Entry) -> TimeInterval {
        guard (e.deleted?.timeIntervalSince1970 ?? 0) >= deletedFollows else { return recentlyDeletedDays }
        return min(recentlyDeletedDays, keep.seconds.map { $0 / 86400 } ?? recentlyDeletedDays)
    }
    private var deletedFollows: Double { setting("deleted.follows").flatMap(Double.init) ?? 0 }

    /// Entries, those in Recently Deleted too, that a shorter keep period would remove for good.
    func olderThan(_ k: Keep, now: Date = Date()) -> Int {
        guard let s = k.seconds else { return 0 }
        return query("SELECT COUNT(*) FROM entries WHERE COALESCE(deleted, copied) < ?", [now.timeIntervalSince1970 - s], { int($0, 0) }).first.map(Int.init) ?? 0
    }

    var keep: Keep {
        get { query("SELECT value FROM settings WHERE key = 'keep'", [], { colText($0, 0) }).first.flatMap { $0.flatMap(Keep.init) } ?? .days30 }
        set { run("INSERT OR REPLACE INTO settings(key, value) VALUES ('keep', ?)", [newValue.rawValue]) }
    }

    /// A plain setting by key (the panel's place per screen, …): nil when never set.
    func setting(_ key: String) -> String? {
        query("SELECT value FROM settings WHERE key = ?", [key], { colText($0, 0) }).first ?? nil
    }

    func setSetting(_ key: String, _ value: String) {
        run("INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)", [key, value])
    }

    func removeSetting(_ key: String) {
        run("DELETE FROM settings WHERE key = ?", [key])
    }

    // MARK: SQLite plumbing

    struct StoreError: Error { let message: String }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError(message: String(cString: sqlite3_errmsg(db))) }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    nonisolated(unsafe) private static let empty = UnsafeMutablePointer<CChar>.allocate(capacity: 1)

    private func statement(_ sql: String, _ args: [Any?]) -> OpaquePointer? {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else {
            if Self.broken(sqlite3_errcode(db)) { damaged = true }
            FileHandle.standardError.write(Data("SQLite: \(String(cString: sqlite3_errmsg(db))) in \(sql)\n".utf8))
            return nil
        }
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(s, n)
            case let v as Int64: sqlite3_bind_int64(s, n, v)
            case let v as Int: sqlite3_bind_int64(s, n, Int64(v))
            case let v as Double: sqlite3_bind_double(s, n, v)
            // With its length: up to the first NUL a text copied out of a binary or a terminal was cut there. Not a pointer
            // that may be nil for "", which would be NULL.
            case var v as String: v.withUTF8 { b in
                b.withMemoryRebound(to: CChar.self) { _ = sqlite3_bind_text(s, n, $0.baseAddress ?? UnsafePointer(Self.empty), Int32($0.count), Self.transient) } }
            case let v as Data where v.isEmpty: sqlite3_bind_zeroblob(s, n, 0)   // an empty marker type is still a type
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(s, n, $0.baseAddress, Int32(v.count), Self.transient) }
            default: sqlite3_bind_null(s, n)
            }
        }
        return s
    }

    @discardableResult
    private func run(_ sql: String, _ args: [Any?] = []) -> Bool {
        guard let s = statement(sql, args) else { failed = true; return false }
        defer { sqlite3_finalize(s) }
        var rc = sqlite3_step(s)
        while rc == SQLITE_ROW { rc = sqlite3_step(s) }
        if Self.broken(rc) { damaged = true }
        if rc != SQLITE_DONE { failed = true; FileHandle.standardError.write(Data("SQLite: \(String(cString: sqlite3_errmsg(db))) in \(sql)\n".utf8)) }
        return rc == SQLITE_DONE
    }

    private func query<T>(_ sql: String, _ args: [Any?], _ row: (OpaquePointer) -> T) -> [T] { rows(sql, args, row).rows }

    /// The rows, or nil when the read broke off before the end: for whoever deletes what is not in the answer.
    private func queryAll<T>(_ sql: String, _ args: [Any?], _ row: (OpaquePointer) -> T) -> [T]? {
        let r = rows(sql, args, row)
        return r.whole ? r.rows : nil
    }

    private func rows<T>(_ sql: String, _ args: [Any?], _ row: (OpaquePointer) -> T) -> (rows: [T], whole: Bool) {
        guard let s = statement(sql, args) else { return ([], false) }
        defer { sqlite3_finalize(s) }
        var out: [T] = []
        var rc = sqlite3_step(s)
        while rc == SQLITE_ROW { out.append(row(s)); rc = sqlite3_step(s) }
        if Self.broken(rc) { damaged = true }
        return (out, rc == SQLITE_DONE)
    }
}

private func int(_ s: OpaquePointer, _ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
private func colText(_ s: OpaquePointer, _ i: Int32) -> String? {
    guard sqlite3_column_type(s, i) != SQLITE_NULL, let p = sqlite3_column_text(s, i) else { return nil }
    return String(decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(s, i))), as: UTF8.self)   // a NUL is a character
}
private func blob(_ s: OpaquePointer, _ i: Int32) -> Data? {
    guard sqlite3_column_type(s, i) != SQLITE_NULL else { return nil }
    let n = Int(sqlite3_column_bytes(s, i))
    guard n > 0, let p = sqlite3_column_blob(s, i) else { return Data() }
    return Data(bytes: p, count: n)
}
