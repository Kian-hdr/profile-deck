import SwiftUI

/// Owns transient drag state locally so mouse movement does not invalidate the
/// manager's toolbar, tabs, editor, and account actions. Geometry updates are
/// cached without publishing redraws.
struct CardReorderStack<ID: Hashable, Content: View>: View {
    let ids: [ID]
    var move: (ID, ID?) -> Void
    @ViewBuilder var content: (ID) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var geometry = FrameCache()
    @State private var dragLayout: CardReorderLayout<ID>?
    @State private var dragDestination = 0
    @State private var dragOffset: CGFloat = 0
    @State private var returningCardID: ID?
    @State private var cancelled = false
    @GestureState private var dragInProgress = false
    private let coordinateSpace = "card-reorder"
    private let cardSpacing: CGFloat = 10

    var body: some View {
        ScrollView {
            VStack(spacing: cardSpacing) {
                ForEach(ids, id: \.self) { id in
                    ZStack {
                        content(id)
                            .offset(y: visualOffset(for: id))
                            .simultaneousGesture(reorderGesture(for: id))
                    }
                    // Keep the original layout slot during a mouse drag, even
                    // if a usage refresh arrives with different content height.
                    .frame(height: dragLayout?.frames[id]?.height)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(coordinateSpace))
                    } action: { frame in
                        geometry.frames[id] = frame
                    }
                    .zIndex(dragLayout?.source == id || returningCardID == id ? 1 : 0)
                }
            }
            .coordinateSpace(name: coordinateSpace)
            .padding(16)
        }
        .onExitCommand {
            if dragLayout != nil { cancelled = true; finishDrag(commit: false) }
        }
        .onChange(of: dragInProgress) { _, active in
            guard !active else { return }
            cancelled = false
            guard let source = dragLayout?.source else { return }
            // GestureState resets for interrupted gestures too. Let a normal
            // end callback commit first; otherwise return the card in place.
            Task { @MainActor in
                await Task.yield()
                if !dragInProgress, dragLayout?.source == source { finishDrag(commit: false) }
            }
        }
        .onChange(of: ids) { _, newIDs in
            if let layout = dragLayout, layout.ids != newIDs { finishDrag(commit: false) }
            geometry.frames = geometry.frames.filter { newIDs.contains($0.key) }
        }
        .onDisappear { finishDrag(commit: false) }
    }

    private func visualOffset(for id: ID) -> CGFloat {
        guard let layout = dragLayout else { return 0 }
        return layout.source == id ? dragOffset : layout.offset(for: id, destination: dragDestination)
    }

    private func reorderGesture(for id: ID) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(coordinateSpace))
            .updating($dragInProgress) { _, active, _ in active = true }
            .onChanged { value in
                guard !cancelled else { return }
                if dragLayout == nil {
                    let layout = CardReorderLayout(ids: ids, source: id, frames: geometry.frames, spacing: cardSpacing)
                    guard let index = layout.sourceIndex, layout.destination(pointerY: value.startLocation.y) != nil else { return }
                    dragLayout = layout
                    dragDestination = index
                    returningCardID = nil
                }
                guard let layout = dragLayout, layout.source == id else { return }
                // The dragged card moves directly. Its neighbors spring only
                // when crossing a new destination midpoint.
                dragOffset = value.translation.height
                if let destination = layout.destination(pointerY: value.location.y), destination != dragDestination {
                    withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.24, dampingFraction: 0.88)) {
                        dragDestination = destination
                    }
                }
            }
            .onEnded { value in
                guard !cancelled, let layout = dragLayout, layout.source == id else { return }
                if let destination = layout.destination(pointerY: value.location.y) { dragDestination = destination }
                finishDrag(commit: layout.acceptsDrop(at: value.location))
            }
    }

    private func finishDrag(commit: Bool) {
        guard let layout = dragLayout else { return }
        let destination = dragDestination
        let source = layout.source
        let shouldCommit = commit && layout.ids == ids && layout.sourceIndex != destination
        returningCardID = source
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28), completionCriteria: .logicallyComplete) {
            if shouldCommit { move(source, layout.beforeID(at: destination)) }
            dragLayout = nil
            dragDestination = 0
            dragOffset = 0
        } completion: {
            if returningCardID == source { returningCardID = nil }
        }
    }

    @MainActor private final class FrameCache {
        var frames: [ID: CGRect] = [:]
    }
}
