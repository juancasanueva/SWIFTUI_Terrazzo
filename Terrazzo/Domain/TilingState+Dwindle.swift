import CoreGraphics

/// Commands of the dwindle layout's splits.
extension TilingState {
    /// True while any workspace on screen uses the dwindle layout.
    func showsDwindle(context: TilingContext) -> Bool {
        context.screens.contains { isDwindle($0.key, context: context) }
    }

    /// Turns the split holding the window from side by side to one above the other, or back.
    mutating func toggleSplit(of id: WindowID, context: TilingContext) {
        guard let (key, tile, splits) = dwindleSplits(of: id, context: context),
            let area = area(of: key, context: context)
        else { return }
        workspaces[key]?.splits = splits.togglingSplit(of: tile, in: area, gap: context.policy.gap)
    }

    /// Exchanges the two sides of the split holding the window. The tiles follow their places in the tree.
    mutating func swapSplit(of id: WindowID, context: TilingContext) {
        guard let (key, tile, splits) = dwindleSplits(of: id, context: context),
            let (swapped, order) = splits.swappingSides(of: tile), var workspace = workspaces[key]
        else { return }
        let tiles = workspace.tiles
        let active = workspace.activeTile
        workspace.tiles = order.map { tiles[$0] }
        workspace.activeTile = order.firstIndex(of: active) ?? active
        workspace.splits = swapped
        workspaces[key] = workspace
    }

    private func dwindleSplits(of id: WindowID, context: TilingContext) -> (WorkspaceKey, Int, SplitTree)? {
        guard let key = key(of: id), isDwindle(key, context: context), let workspace = workspaces[key],
            let tile = workspace.tiles.firstIndex(where: { $0.windows.contains(id) }),
            let splits = SplitTree.synced(workspace.splits, count: workspace.tiles.count)
        else { return nil }
        return (key, tile, splits)
    }
}
