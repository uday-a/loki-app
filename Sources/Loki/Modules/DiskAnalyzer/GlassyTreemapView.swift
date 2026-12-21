import AppKit
import SwiftUI

/// A rendered tile inside the Glassy Treemap.
public struct TreemapTile: Identifiable, Sendable {
    public let id: String
    public let node: DiskNode
    public let rect: CGRect
    public let percentage: Double

    public var name: String { node.name }
    public var bytes: Int64 { node.bytes }
    public var category: StorageCategory { node.category }
    public var isDirectory: Bool { node.isDirectory }
    public var formattedSize: String { node.formattedSize }
}

/// Binary kd-tree squarified partition layout generator.
public enum TreemapLayoutGenerator: Sendable {
    public static func generate(from nodes: [DiskNode], in targetRect: CGRect) -> [TreemapTile] {
        let valid = nodes.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
        guard !valid.isEmpty, targetRect.width > 20, targetRect.height > 20 else { return [] }
        let total = valid.reduce(0) { $0 + $1.bytes }
        guard total > 0 else { return [] }

        func partition(slice: ArraySlice<DiskNode>, rect: CGRect) -> [TreemapTile] {
            if slice.count == 1, let first = slice.first {
                let pct = Double(first.bytes) / Double(total)
                return [TreemapTile(id: first.id, node: first, rect: rect, percentage: pct)]
            }

            let sliceTotal = slice.reduce(0) { $0 + $1.bytes }
            guard sliceTotal > 0 else { return [] }

            var accumulated: Int64 = 0
            var splitIndex = slice.startIndex
            var minDiff = Int64.max
            for i in slice.indices {
                accumulated += slice[i].bytes
                let diff = abs(accumulated - (sliceTotal - accumulated))
                if diff < minDiff {
                    minDiff = diff
                    splitIndex = i + 1
                }
            }
            if splitIndex >= slice.endIndex { splitIndex = slice.endIndex - 1 }
            if splitIndex <= slice.startIndex { splitIndex = slice.startIndex + 1 }

            let leftSlice = slice[slice.startIndex..<splitIndex]
            let rightSlice = slice[splitIndex..<slice.endIndex]
            let leftRatio = max(0.04, min(0.96, CGFloat(leftSlice.reduce(0) { $0 + $1.bytes }) / CGFloat(sliceTotal)))

            let gap: CGFloat = 3
            if rect.width >= rect.height {
                let leftW = max(8, (rect.width - gap) * leftRatio)
                let rightW = max(8, rect.width - leftW - gap)
                let leftRect = CGRect(x: rect.origin.x, y: rect.origin.y, width: leftW, height: rect.height)
                let rightRect = CGRect(x: rect.origin.x + leftW + gap, y: rect.origin.y, width: rightW, height: rect.height)
                return partition(slice: leftSlice, rect: leftRect) + partition(slice: rightSlice, rect: rightRect)
            } else {
                let topH = max(8, (rect.height - gap) * leftRatio)
                let bottomH = max(8, rect.height - topH - gap)
                let topRect = CGRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: topH)
                let bottomRect = CGRect(x: rect.origin.x, y: rect.origin.y + topH + gap, width: rect.width, height: bottomH)
                return partition(slice: leftSlice, rect: topRect) + partition(slice: rightSlice, rect: bottomRect)
            }
        }

        return partition(slice: valid[...], rect: targetRect)
    }
}

/// Interactive macOS Liquid Glass Treemap chart visualizer.
public struct GlassyTreemapView: View {
    let nodes: [DiskNode]
    @Binding var selectedNodeId: String?
    let showFloatingPill: Bool
    let onNavigate: (URL) -> Void
    let onQuickLook: (URL) -> Void
    let onReveal: (URL) -> Void

    @State private var hoveredTileId: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalSelectedTileId: String? = nil

    public init(
        nodes: [DiskNode],
        selectedNodeId: Binding<String?> = .constant(nil),
        showFloatingPill: Bool = true,
        onNavigate: @escaping (URL) -> Void,
        onQuickLook: @escaping (URL) -> Void,
        onReveal: @escaping (URL) -> Void
    ) {
        self.nodes = nodes
        self._selectedNodeId = selectedNodeId
        self.showFloatingPill = showFloatingPill
        self.onNavigate = onNavigate
        self.onQuickLook = onQuickLook
        self.onReveal = onReveal
    }

    public var body: some View {
        GeometryReader { geo in
            let tiles = TreemapLayoutGenerator.generate(from: nodes, in: CGRect(origin: .zero, size: geo.size))
            let activeSelectedId = selectedNodeId ?? internalSelectedTileId

            ZStack(alignment: .bottom) {
                // Background canvas
                RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                    .fill(UI.surfaceRaised.opacity(0.15))

                // Tiles
                ForEach(tiles) { tile in
                    let isHovered = hoveredTileId == tile.id
                    let isSelected = activeSelectedId == tile.id

                    treemapTileView(tile: tile, isHovered: isHovered, isSelected: isSelected)
                        .frame(width: max(1, tile.rect.width), height: max(1, tile.rect.height))
                        // Before .position: after it the view (and its hover area) is the whole treemap.
                        .actionTooltip(tile.isDirectory ? "Select \(tile.node.name) · double-click to open" : "Select \(tile.node.name) · double-click for Quick Look", enabled: !showFloatingPill)
                        .position(x: tile.rect.midX, y: tile.rect.midY)
                        .onHover { inside in
                            withAnimation(reduceMotion ? nil : UI.Motion.quick) {   // hover: a short ease, no bounce
                                hoveredTileId = inside ? tile.id : (hoveredTileId == tile.id ? nil : hoveredTileId)
                            }
                        }
                        .onTapGesture(count: 2) {
                            if tile.isDirectory {
                                onNavigate(tile.node.url)
                            } else {
                                onQuickLook(tile.node.url)
                            }
                        }
                        .onTapGesture(count: 1) {
                            withAnimation(reduceMotion ? nil : UI.Motion.release) {
                                if selectedNodeId == tile.id {
                                    selectedNodeId = nil
                                } else {
                                    selectedNodeId = tile.id
                                }
                            }
                        }
                        .contextMenu {
                            if tile.isDirectory {
                                Button("Open folder") { onNavigate(tile.node.url) }
                            }
                            Button("Quick Look") { onQuickLook(tile.node.url) }
                            Button("Show in Finder") { onReveal(tile.node.url) }
                            Divider()
                            Button("Copy path") {
                                copyPath(for: tile.node)
                            }
                        }
                }

                // Floating Inspection Glass Card (only in full-width treemap mode)
                if showFloatingPill, let activeTile = tiles.first(where: { $0.id == (hoveredTileId ?? activeSelectedId) }) {
                    inspectionPill(for: activeTile)
                        .padding(.horizontal, UI.spaceLG)
                        .padding(.bottom, UI.spaceMD)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.95)),
                            removal: .opacity
                        ))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                    .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
            )
        }
    }

    private func treemapTileView(tile: TreemapTile, isHovered: Bool, isSelected: Bool) -> some View {
        ZStack {
            // Liquid glass background
            RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                .fill(tile.category.color.opacity(isSelected ? 0.45 : (isHovered ? 0.35 : 0.20)))

            // Specular glass shine
            RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(isHovered ? 0.22 : 0.08), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if !isSelected {
                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                    .strokeBorder(isHovered ? tile.category.color.opacity(0.9) : Color.white.opacity(0.12),
                                  lineWidth: isHovered ? 1.4 : 0.8)
            }

            // Content if tile is large enough
            if tile.rect.width >= 55 && tile.rect.height >= 34 {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: tile.isDirectory ? "folder.fill" : "doc.fill")
                            .font(.system(size: min(12, tile.rect.height / 3)))
                            .foregroundStyle(tile.category.color)

                        Text(tile.name)
                            .font(.system(size: min(12, max(9, tile.rect.width / 10)), weight: .medium))
                            .foregroundStyle(UI.textPrimary)
                            .lineLimit(1)
                    }

                    if tile.rect.height >= 48 {
                        Text(tile.formattedSize)
                            .font(.system(size: 10, weight: .regular).monospacedDigit())
                            .foregroundStyle(UI.textSecondary)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .contentShape(Rectangle())
    }

    private func inspectionPill(for tile: TreemapTile) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(tile.category.color)
                .frame(width: 10, height: 10)

            Image(systemName: tile.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 13))
                .foregroundStyle(tile.category.color)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(tile.name)
                        .font(UI.cardTitleFont)
                        .foregroundStyle(UI.textPrimary)
                    if tile.isDirectory && tile.node.childCount > 0 {
                        Text("\(tile.node.childCount) items")
                            .font(.system(size: 10))
                            .foregroundStyle(UI.textTertiary)
                    }
                }
                Text(tile.node.displayPath)
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 1) {
                Text(tile.formattedSize)
                    .font(UI.cardTitleFont.monospacedDigit())
                    .foregroundStyle(UI.textPrimary)
                Text(String(format: "%.1f%% of folder", tile.percentage * 100))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
            }

            HStack(spacing: 4) {
                if tile.isDirectory {
                    Button {
                        onNavigate(tile.node.url)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Open")
                                .font(UI.captionFont)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                        }
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Open this folder")
                }

                ActionIconButton(
                    id: "ql-treemap-\(tile.id)",
                    symbol: "eye",
                    label: "Quick Look"
                ) {
                    onQuickLook(tile.node.url)
                }

                ActionIconButton(
                    id: "reveal-treemap-\(tile.id)",
                    symbol: "folder",
                    label: "Show in Finder"
                ) {
                    onReveal(tile.node.url)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, UI.spaceSM)
        .background(
            RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                .fill(UI.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                .strokeBorder(UI.overlayBorder)
        )
    }

    private func copyPath(for node: DiskNode) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(node.url.path, forType: .string)
    }
}
