// A search typed on the wrong keyboard layout still finds: «ghbdtn» is «привет» typed on the English one, «руддщ» is
// «hello» typed on the Russian one. Only when nothing holds what was typed as it stands, the same key presses are read
// on the other layouts turned on in System Settings > Keyboard, in their order there, and the first reading that finds
// something is shown. So a search that finds anything never changes, and nobody has anything to turn on; with one
// layout nothing happens. The field keeps what was typed.
import Foundation

/// What each key types on one layout, alone and with Shift.
struct KeyLayout: Equatable {
    struct Key: Hashable { var code: UInt16, shift: Bool }
    private(set) var types: [Key: Character] = [:]
    private(set) var keys: [Character: Key] = [:]

    /// `typed` in key order: a character two keys type belongs to the first.
    init(_ typed: [(Key, Character)]) {
        for (k, c) in typed {
            types[k] = c
            if keys[c] == nil { keys[c] = k }
        }
    }
}

/// `text`, typed on `from`, as the same keys type it on `to`. A character `from` has no key for stays as it is (pasted, or
/// typed with a dead key); nil when nothing changes or a key types nothing there.
func retyped(_ text: String, from: KeyLayout, to: KeyLayout) -> String? {
    var out = ""
    for c in text {
        guard let k = from.keys[c] else { out.append(c); continue }
        guard let t = to.types[k] else { return nil }
        out.append(t)
    }
    return out == text ? nil : out
}

/// The readings of `text` on the other layouts, each once. `current` is the layout in use now; when it cannot have typed
/// the text (the person has switched since), the first other one that can is taken as the one it was typed on.
func otherReadings(_ text: String, current: KeyLayout, enabled: [KeyLayout]) -> [String] {
    func typesAll(_ l: KeyLayout) -> Bool { text.allSatisfy { $0.isWhitespace || l.keys[$0] != nil } }
    guard let from = typesAll(current) ? current : enabled.first(where: typesAll) else { return [] }
    var out: [String] = []
    for l in enabled where l != from {
        if let t = retyped(text, from: from, to: l), !out.contains(t) { out.append(t) }
    }
    return out
}
