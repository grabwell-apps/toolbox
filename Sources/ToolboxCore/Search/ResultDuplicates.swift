import Foundation

/// Duplicates, unique and distinct results by one column of the search results (header menu). Two items are copies
/// when that column shows the same text (case and accents ignored); empty values never match.
public struct ResultGrouping: Equatable, Codable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Every item whose value appears more than once, copies next to each other.
        case duplicates
        /// The same, without the item that stands for each group.
        case duplicatesExceptFirst
        /// Items whose value appears only once.
        case unique
        /// One item for each value.
        case distinct

        public var title: String {
            switch self {
            case .duplicates: return L("Duplicates")
            case .duplicatesExceptFirst: return L("Duplicates Except the First")
            case .unique: return L("Unique")
            case .distinct: return L("Distinct (One of Each)")
            }
        }
    }

    /// Which copy stands for its group (kept out by "except the first", shown by "distinct").
    public enum Pick: String, Codable, CaseIterable, Sendable {
        case first, newest, oldest, largest, smallest
        public var title: String {
            switch self {
            case .first: return L("First in the List")
            case .newest: return L("Newest")
            case .oldest: return L("Oldest")
            case .largest: return L("Largest")
            case .smallest: return L("Smallest")
            }
        }
    }

    public var mode: Mode
    public var column: String
    public var pick: Pick

    public init(mode: Mode, column: String, pick: Pick = .first) {
        self.mode = mode; self.column = column; self.pick = pick
    }

    /// For the status bar: "Duplicates by Size".
    public func describe(columnTitle: String) -> String {
        let base = Lf(L("%@ by %@"), mode.title, columnTitle)
        guard pick != .first, mode == .distinct || mode == .duplicatesExceptFirst else { return base }
        return base + " (" + Lf(L("keeps %@"), pick.title.lowercased()) + ")"
    }

    public struct Output: Equatable, Sendable {
        public var items: [UInt32]
        /// Rows that start a new group (a divider line is drawn above them); the first row is left out.
        public var groupStarts: Set<Int>
        public var groups: Int
    }

    /// `items` in their sorted order; `key` gives the column's text; `size` and `date` choose the copy that stands
    /// for a group.
    public func apply(_ items: [UInt32], key: (UInt32) -> String, size: (UInt32) -> Int64 = { _ in 0 },
                      date: (UInt32) -> Double = { _ in 0 }) -> Output {
        var order: [String] = []
        var members: [String: [UInt32]] = [:]
        var singles: [(Int, UInt32)] = []          // empty values: always on their own
        for (n, i) in items.enumerated() {
            let k = FileIndex.fold(key(i).trimmingCharacters(in: .whitespaces))
            if k.isEmpty { singles.append((n, i)); continue }
            if members[k] == nil { order.append(k); members[k] = [] }
            members[k]!.append(i)
        }
        func representative(_ g: [UInt32]) -> UInt32 {
            switch pick {
            case .first: return g[0]
            case .newest: return g.max { date($0) < date($1) } ?? g[0]
            case .oldest: return g.min { date($0) < date($1) } ?? g[0]
            case .largest: return g.max { size($0) < size($1) } ?? g[0]
            case .smallest: return g.min { size($0) < size($1) } ?? g[0]
            }
        }
        var out: [UInt32] = []
        var starts = Set<Int>()
        var groups = 0
        switch mode {
        case .duplicates, .duplicatesExceptFirst:
            for k in order {
                guard let g = members[k], g.count > 1 else { continue }
                let rep = representative(g)
                let shown = mode == .duplicates ? g : g.filter { $0 != rep }
                if !out.isEmpty { starts.insert(out.count) }
                out.append(contentsOf: shown)
                groups += 1
            }
        case .unique:
            let once = Set(order.filter { members[$0]!.count == 1 }.map { members[$0]![0] })
            // Keep the list's order: single-valued items and empty values.
            let empties = Set(singles.map(\.1))
            out = items.filter { once.contains($0) || empties.contains($0) }
            groups = out.count
        case .distinct:
            let reps = Set(order.map { representative(members[$0]!) })
            let empties = Set(singles.map(\.1))
            out = items.filter { reps.contains($0) || empties.contains($0) }
            groups = out.count
        }
        return Output(items: out, groupStarts: starts, groups: groups)
    }
}
