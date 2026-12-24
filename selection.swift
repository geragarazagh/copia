// Selecting like Finder: a click picks one, ⌘-click adds or removes one, ⇧-click picks the range from the last
// plain or ⌘-clicked row, ⌘A picks everything shown, the arrows move, ⇧-arrows stretch. What Finder does not have
// is the order: the selection remembers the order things were picked in, and the copy pastes them in that order
// (the badges 1…N show it). ⌘A picks in copy order, oldest first, so a pasted batch reads as it was copied.
// Pure logic, no AppKit: tested by ./test selection.

struct Selection: Equatable {
    private(set) var order: [Int64] = []
    /// Where a ⇧-range starts, and what was picked before the range (a new ⇧-click replaces only the range).
    private(set) var anchor: Int64?
    private var base: [Int64] = []
    /// The row the arrows move from: the last one clicked or reached.
    private(set) var cursor: Int64?

    var isEmpty: Bool { order.isEmpty }
    var count: Int { order.count }
    func contains(_ id: Int64) -> Bool { order.contains(id) }

    /// 1…N in the order of picking, shown only when two or more are picked.
    func badge(_ id: Int64) -> Int? {
        guard order.count >= 2, let i = order.firstIndex(of: id) else { return nil }
        return i + 1
    }

    mutating func clear() { self = Selection() }

    /// A plain click: only this one.
    mutating func click(_ id: Int64) {
        order = [id]; anchor = id; base = []; cursor = id
    }

    /// ⌘-click: adds at the end of the order, or takes out.
    mutating func toggle(_ id: Int64) {
        if let i = order.firstIndex(of: id) { order.remove(at: i) } else { order.append(id) }
        anchor = id; cursor = id
        base = order.filter { $0 != id }
    }

    /// ⇧-click or ⇧-arrow: the range from the anchor to `id` in the shown list, added to what was picked before it,
    /// in the direction the range was stretched.
    mutating func extend(to id: Int64, in list: [Int64]) {
        guard let a = anchor, let ia = list.firstIndex(of: a), let ib = list.firstIndex(of: id) else { click(id); return }
        let range = ia <= ib ? Array(list[ia...ib]) : Array(list[ib...ia].reversed())
        order = base + range.filter { !base.contains($0) }
        cursor = id
    }

    /// ⌘A: everything shown. What was already picked keeps its numbers; the rest follows in the order it was copied
    /// (`list` is newest first, as the panel shows it). 0.4 renumbered everything in copy order, so three rows picked
    /// 1, 2, 3 from the top read 3, 2, 1 after ⌘A (his recording of the big window).
    mutating func all(_ list: [Int64]) {
        let all = Set(list), kept = order.filter(all.contains), had = Set(kept)
        order = kept + list.reversed().filter { !had.contains($0) }
        anchor = list.first; base = []; cursor = list.first
    }

    /// ↑ ↓ (and ⇧): one step from the cursor in the shown list; with nothing picked, the first row.
    mutating func move(_ step: Int, in list: [Int64], extending: Bool) {
        guard !list.isEmpty else { return }
        let next: Int64
        if let c = cursor, let i = list.firstIndex(of: c) {
            next = list[max(0, min(list.count - 1, i + step))]
        } else {
            next = step > 0 ? list[0] : list[list.count - 1]
        }
        if extending && anchor != nil && list.contains(anchor!) { extend(to: next, in: list) } else { click(next) }
    }

    /// After a delete: the gone ones leave the order.
    mutating func remove(_ ids: Set<Int64>) {
        order.removeAll { ids.contains($0) }
        base.removeAll { ids.contains($0) }
        if let a = anchor, ids.contains(a) { anchor = order.last }
        if let c = cursor, ids.contains(c) { cursor = order.last }
    }
}

/// The paste queue's waiting places after `added` join it. Copies join in the order set in Settings (Paste Order): at the
/// end, or, newest first, in front and the latest first. Rows picked in a list carry their numbers, and the numbers are
/// the order they paste in whatever the setting says: at the end, or, newest first, in front of what waits.
func queueOrder(_ pending: [Int], adding added: [Int], newestFirst: Bool, numbered: Bool) -> [Int] {
    guard newestFirst else { return pending + added }
    return (numbered ? added : added.reversed()) + pending
}

/// What Esc does in the panel once no preview is open.
enum EscStep: Equatable { case clear(keeping: Selection), close }

/// Esc after a search keeps what was found and picked, so the list comes back with it among its neighbours: what was
/// copied just before and after it is what one often came for. `landed` is the pick such an Esc left; the next Esc
/// closes, so it is still two from a search to nothing, as Spotlight's. A pick made or changed since is let go first,
/// as before. A pick the search does not show (made before it) is not what was found and goes with the search.
func escStep(filtered: Bool, searching: Bool, picked: Selection, shown: [Int64], landed: Selection?) -> EscStep {
    if filtered {
        if let c = picked.cursor, picked.contains(c), shown.contains(c) { return .clear(keeping: picked) }
        return .clear(keeping: Selection())
    }
    if searching { return .clear(keeping: Selection()) }
    return picked.isEmpty || picked == landed ? .close : .clear(keeping: Selection())
}

/// Where a list `content` tall scrolls to (its top edge) so that a row stands in the middle of `sight`, or as near as the
/// ends of the list allow.
func scrollTop(rowMiddle y: Double, sight: Double, content: Double) -> Double {
    max(0, min(y - sight / 2, content - sight))
}
