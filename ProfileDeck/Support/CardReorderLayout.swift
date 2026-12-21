import Foundation

/// Geometry captured at the beginning of a drag. Cards retain their original
/// identities and layout slots until the pointer is released; only their visual
/// offsets change while the order is being previewed.
struct CardReorderLayout<ID: Hashable>: Equatable {
    let ids: [ID]
    let source: ID
    let frames: [ID: CGRect]
    let spacing: CGFloat

    var sourceIndex: Int? { ids.firstIndex(of: source) }
    var remaining: [ID] { ids.filter { $0 != source } }

    /// Compare the pointer itself to neighboring midpoints. This keeps a tall,
    /// expanded version card reorderable when it is grabbed by its header.
    func destination(pointerY: CGFloat) -> Int? {
        guard sourceIndex != nil, ids.allSatisfy({ frames[$0] != nil }) else { return nil }
        return remaining.firstIndex { id in frames[id].map { pointerY < $0.midY } ?? false } ?? remaining.count
    }

    func beforeID(at destination: Int) -> ID? {
        remaining.indices.contains(destination) ? remaining[destination] : nil
    }

    func offset(for id: ID, destination: Int) -> CGFloat {
        guard let sourceIndex, let position = ids.firstIndex(of: id), let sourceFrame = frames[source], id != source else { return 0 }
        let distance = sourceFrame.height + spacing
        if sourceIndex < destination && position > sourceIndex && position <= destination { return -distance }
        if destination < sourceIndex && position >= destination && position < sourceIndex { return distance }
        return 0
    }

    func acceptsDrop(at location: CGPoint) -> Bool {
        guard let first = ids.first.flatMap({ frames[$0] }), let last = ids.last.flatMap({ frames[$0] }) else { return false }
        return first.union(last).insetBy(dx: -12, dy: -18).contains(location)
    }
}
