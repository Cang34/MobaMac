import Foundation

public enum SplitAxis: String, Codable, Sendable, Equatable {
    case horizontal // side-by-side (left | right)
    case vertical   // stacked (top / bottom)
}

/// Recursive binary layout tree supporting arbitrary horizontal/vertical splits within a tab.
public indirect enum SplitNode: Identifiable, Equatable, Codable, Sendable {
    case pane(UUID)
    case split(id: UUID, axis: SplitAxis, ratio: Double, first: SplitNode, second: SplitNode)

    public var id: UUID {
        switch self {
        case .pane(let paneId): return paneId
        case .split(let id, _, _, _, _): return id
        }
    }

    public var allPaneIDs: [UUID] {
        switch self {
        case .pane(let id):
            return [id]
        case .split(_, _, _, let first, let second):
            return first.allPaneIDs + second.allPaneIDs
        }
    }

    public var paneCount: Int {
        allPaneIDs.count
    }

    public func contains(paneId: UUID) -> Bool {
        switch self {
        case .pane(let id):
            return id == paneId
        case .split(_, _, _, let first, let second):
            return first.contains(paneId: paneId) || second.contains(paneId: paneId)
        }
    }

    /// Splits the node containing `targetPaneId` into a new split with `newPaneId` on the right/bottom.
    public func splitting(
        paneId targetPaneId: UUID,
        axis: SplitAxis,
        newPaneId: UUID,
        ratio: Double = 0.5
    ) -> SplitNode {
        switch self {
        case .pane(let id):
            if id == targetPaneId {
                return .split(
                    id: UUID(),
                    axis: axis,
                    ratio: min(max(ratio, 0.15), 0.85),
                    first: .pane(id),
                    second: .pane(newPaneId)
                )
            }
            return self
        case .split(let id, let existingAxis, let existingRatio, let first, let second):
            return .split(
                id: id,
                axis: existingAxis,
                ratio: existingRatio,
                first: first.splitting(paneId: targetPaneId, axis: axis, newPaneId: newPaneId, ratio: ratio),
                second: second.splitting(paneId: targetPaneId, axis: axis, newPaneId: newPaneId, ratio: ratio)
            )
        }
    }

    /// Removes `targetPaneId` and collapses its parent split so the sibling fills the space.
    /// Returns `nil` if the root itself was that single pane.
    public func removing(paneId targetPaneId: UUID) -> SplitNode? {
        switch self {
        case .pane(let id):
            return id == targetPaneId ? nil : self
        case .split(let id, let axis, let ratio, let first, let second):
            let nextFirst = first.removing(paneId: targetPaneId)
            let nextSecond = second.removing(paneId: targetPaneId)
            switch (nextFirst, nextSecond) {
            case (nil, nil):
                return nil
            case (let remaining?, nil):
                return remaining
            case (nil, let remaining?):
                return remaining
            case (let f?, let s?):
                return .split(id: id, axis: axis, ratio: ratio, first: f, second: s)
            }
        }
    }

    public func updatingRatio(splitId: UUID, ratio: Double) -> SplitNode {
        let clamped = min(max(ratio, 0.12), 0.88)
        switch self {
        case .pane:
            return self
        case .split(let id, let axis, let existingRatio, let first, let second):
            return .split(
                id: id,
                axis: axis,
                ratio: id == splitId ? clamped : existingRatio,
                first: first.updatingRatio(splitId: splitId, ratio: clamped),
                second: second.updatingRatio(splitId: splitId, ratio: clamped)
            )
        }
    }

    public static func makeFourPaneGrid(
        topLeft: UUID,
        topRight: UUID,
        bottomLeft: UUID,
        bottomRight: UUID
    ) -> SplitNode {
        .split(
            id: UUID(),
            axis: .vertical,
            ratio: 0.5,
            first: .split(id: UUID(), axis: .horizontal, ratio: 0.5, first: .pane(topLeft), second: .pane(topRight)),
            second: .split(id: UUID(), axis: .horizontal, ratio: 0.5, first: .pane(bottomLeft), second: .pane(bottomRight))
        )
    }
}
