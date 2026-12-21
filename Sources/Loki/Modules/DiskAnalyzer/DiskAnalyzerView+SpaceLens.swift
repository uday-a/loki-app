import AppKit
import QuickLook
import SwiftUI

extension DiskAnalyzerView {
    // MARK: - Detail: Space Lens (CleanMyMac Space Lens style)

    var spaceLensDetailPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header Bar
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.3x3.topleft.filled")
                            .font(.system(size: 15))
                            .foregroundStyle(UI.diskAccent)
                        Text("Space Lens and treemap")
                            .font(UI.titleFont)
                            .foregroundStyle(UI.textPrimary)
                    }
                    Text("Interactive directory explorer with proportional area treemap, size gauges, and drill-down.")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    Text(AppCleanerProtection.formatBytes(service.currentDirectoryTotalBytes))
                        .font(UI.titleFont.monospacedDigit())
                        .foregroundStyle(UI.textPrimary)
                    Text("\(service.currentDirectoryTotalItems) \(service.currentDirectoryTotalItems == 1 ? "item" : "items") in folder")
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textTertiary)
                }
            }
            .padding(.bottom, 2)

            Divider()

            // Top Navigation & Jump Toolbar
            HStack(spacing: 8) {
                Button {
                    service.navigateUp()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                        Text("Back")
                            .font(UI.captionFont)
                    }
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(service.currentDirectoryURL.path == "/")
                .actionTooltip("Go to parent directory")

                Divider().frame(height: 16)

                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(UI.diskAccent)

                spaceLensBreadcrumbs

                Spacer()

                // Quick Jump Menu
                Menu {
                    Button("Home (~/)") { service.navigateTo(url: FileManager.default.homeDirectoryForCurrentUser) }
                    Button("Applications (/Applications)") { service.navigateTo(url: URL(fileURLWithPath: "/Applications")) }
                    Button("Downloads (~/Downloads)") { service.navigateTo(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")) }
                    Button("Library (~/Library)") { service.navigateTo(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")) }
                    Button("Documents (~/Documents)") { service.navigateTo(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")) }
                    Button("Desktop (~/Desktop)") { service.navigateTo(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")) }
                    Button("Movies (~/Movies)") { service.navigateTo(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")) }
                    Button("Developer / Code (~/code)") { service.navigateTo(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("code")) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 10))
                        Text("Jump…")
                            .font(UI.captionFont)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .actionTooltip("Jump to a common folder")

                Divider().frame(height: 16)

                // Sort Order Menu
                Menu {
                    ForEach(SpaceLensSortOrder.allCases) { order in
                        Button {
                            service.spaceLensSortOrder = order
                            service.applySpaceLensSorting()
                        } label: {
                            HStack {
                                Text(order.rawValue)
                                if service.spaceLensSortOrder == order {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 10))
                        Text(service.spaceLensSortOrder == .sizeDescending ? "Size" : (service.spaceLensSortOrder == .nameAscending ? "Name" : "Items"))
                            .font(UI.captionFont)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .actionTooltip("Change the sort order")

                ActionIconButton(
                    id: "reveal-lens-dir",
                    symbol: "folder",
                    label: "Show in Finder"
                ) {
                    NSWorkspace.shared.selectFile(service.currentDirectoryURL.path, inFileViewerRootedAtPath: "")
                }

                Divider().frame(height: 16)

                // View Mode Switcher: List vs Split vs Treemap
                HStack(spacing: 2) {
                    ForEach(SpaceLensViewMode.allCases) { mode in
                        let isActive = service.spaceLensViewMode == mode
                        Button {
                            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                                service.spaceLensViewMode = mode
                            }
                        } label: {
                            Image(systemName: mode.symbolName)
                                .font(.system(size: 11))
                                .foregroundStyle(isActive ? UI.textPrimary : UI.textTertiary)
                                .padding(UI.spaceXS)
                                .background(isActive ? RoundedRectangle(cornerRadius: 4).fill(UI.surfaceRaised) : nil)
                        }
                        .buttonStyle(.plain)
                        .actionTooltip("\(mode.rawValue) view")
                        .accessibilityLabel("\(mode.rawValue) view")
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                    .fill(UI.surfaceRaised.opacity(0.4))
                    .overlay(
                        RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                            .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
                    )
            )

            // Content Area: List, Split, or Treemap
            if service.currentDirectoryNodes.isEmpty {
                if service.isScanning {
                    LoadingRow("Reading folder sizes…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 8) {
                        Text("No items found in this directory")
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textTertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                switch service.spaceLensViewMode {
                case .split:
                    HStack(spacing: 10) {
                        spaceLensListView
                            .frame(width: 360)
                            .frame(maxHeight: .infinity)

                        spaceLensTreemapView(showPill: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .list:
                    spaceLensListView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .treemap:
                    spaceLensTreemapView(showPill: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Divider()

            // Persistent Bottom Info Bar
            HStack(spacing: 8) {
                Text("\(service.currentDirectoryTotalItems) \(service.currentDirectoryTotalItems == 1 ? "item" : "items") in \(service.currentDirectoryURL.lastPathComponent.isEmpty ? "/" : service.currentDirectoryURL.lastPathComponent)")
                    .font(UI.captionFont)
                    .foregroundStyle(UI.textSecondary)

                Text("·")
                    .foregroundStyle(UI.textTertiary)

                Text(AppCleanerProtection.formatBytes(service.currentDirectoryTotalBytes))
                    .font(UI.captionFont.monospacedDigit())
                    .foregroundStyle(UI.textPrimary)

                Spacer()

                Text("Double-click a folder to open it or a file to preview it · Show in Finder to manage")
                    .font(.system(size: 10))
                    .foregroundStyle(UI.textTertiary)
            }
            .padding(.top, UI.spaceXS)
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var spaceLensListView: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let nodes = Array(service.currentDirectoryNodes.enumerated())
                ForEach(nodes, id: \.element.id) { index, node in
                    spaceLensNodeRow(node, isSelected: selectedTreemapNodeId == node.id)

                    if index < nodes.count - 1 {
                        PanelDivider(inset: 36)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                    .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
            )
            .padding(.bottom, UI.spaceXS)
        }
    }

    private func spaceLensTreemapView(showPill: Bool) -> some View {
        GlassyTreemapView(
            nodes: service.currentDirectoryNodes,
            selectedNodeId: $selectedTreemapNodeId,
            showFloatingPill: showPill,
            onNavigate: { service.navigateTo(url: $0) },
            onQuickLook: { quickLookURL = $0 },
            onReveal: { NSWorkspace.shared.selectFile($0.path, inFileViewerRootedAtPath: "") }
        )
        .clipShape(RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
        )
    }

    private var spaceLensBreadcrumbs: some View {
        let components = service.currentDirectoryURL.pathComponents.filter { $0 != "/" }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button {
                    service.navigateTo(url: URL(fileURLWithPath: "/"))
                } label: {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 11))
                        .foregroundStyle(service.currentDirectoryURL.path == "/" ? UI.textPrimary : UI.textSecondary)
                }
                .buttonStyle(.plain)
                .actionTooltip("Go to the startup disk")

                ForEach(Array(components.enumerated()), id: \.offset) { index, component in
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(UI.textTertiary)

                    let isLast = index == components.count - 1
                    let subpath = "/" + components.prefix(index + 1).joined(separator: "/")
                    Button {
                        service.navigateTo(url: URL(fileURLWithPath: subpath))
                    } label: {
                        Text(component)
                            .font(isLast ? UI.bodyMediumFont : UI.bodyFont)
                            .foregroundStyle(isLast ? UI.textPrimary : UI.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isLast)
                    .actionTooltip("Go to \(component)", enabled: !isLast)
                }
            }
        }
    }

    private func spaceLensNodeRow(_ node: DiskNode, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(node.category.color)
                .frame(width: 16)

            Button {
                if node.isDirectory {
                    service.navigateTo(url: node.url)
                } else {
                    quickLookURL = node.url
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(node.name)
                            .font(UI.bodyMediumFont)
                            .foregroundStyle(node.isDirectory ? UI.textPrimary : UI.textSecondary)
                            .lineLimit(1)
                        if node.isDirectory {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(UI.textTertiary.opacity(0.7))
                        }
                    }

                    if node.isDirectory && node.childCount > 0 {
                        Text("\(node.childCount) items")
                            .font(.system(size: 9))
                            .foregroundStyle(UI.textTertiary)
                            .lineLimit(1)
                    } else if let ext = node.url.pathExtension.nilIfEmpty {
                        Text(ext.uppercased())
                            .font(.system(size: 9))
                            .foregroundStyle(UI.textTertiary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .actionTooltip(node.isDirectory ? "Open \(node.name)" : "Quick Look \(node.name)")

            Spacer(minLength: 4)

            let isSizingNode = node.isDirectory && service.sizingNodeIds.contains(node.id) && node.bytes == 0

            // Compact percentage indicator (single-line, non-breaking)
            if !isSizingNode && node.relativePercentage > 0.01 && service.sizingNodeIds.isEmpty {
                Text(String(format: "%.0f%%", node.relativePercentage * 100))
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
                    .lineLimit(1)
                    .frame(width: 38, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }

            // Size readout with live calculating indicator for active folders
            if isSizingNode {
                HStack(spacing: 3) {
                    ProgressView().controlSize(.mini)
                    Text("sizing…")
                        .font(.system(size: 9))
                        .foregroundStyle(UI.textTertiary)
                }
                .frame(width: 76, alignment: .trailing)
            } else {
                Text(node.formattedSize)
                    .font(UI.monoFont)
                    .foregroundStyle(node.bytes >= 1_073_741_824 ? UI.textPrimary : UI.textSecondary)
                    .lineLimit(1)
                    .frame(width: 76, alignment: .trailing)
            }

            HStack(spacing: 1) {
                ActionIconButton(
                    id: "ql-lens-\(node.id)",
                    symbol: "eye",
                    label: "Quick Look"
                ) {
                    quickLookURL = node.url
                }

                ActionIconButton(
                    id: "reveal-lens-\(node.id)",
                    symbol: "folder",
                    label: "Show in Finder"
                ) {
                    NSWorkspace.shared.selectFile(node.url.path, inFileViewerRootedAtPath: "")
                }
            }
        }
        .padding(.horizontal, UI.spaceSM)
        .padding(.vertical, 5)
        .background(isSelected ? UI.diskAccent.opacity(0.2) : Color.clear)
        .animation(reduceMotion ? nil : UI.Motion.quick, value: isSelected)
        .interactiveRowHover()
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onTapGesture {
            selectedTreemapNodeId = (selectedTreemapNodeId == node.id ? nil : node.id)
        }
        .contextMenu {
            nodeContextMenu(for: node)
        }
    }

    @ViewBuilder
    private func nodeContextMenu(for node: DiskNode) -> some View {
        if node.isDirectory {
            Button("Open folder") { service.navigateTo(url: node.url) }
        }
        Button("Quick Look") { quickLookURL = node.url }
        Button("Show in Finder") { NSWorkspace.shared.selectFile(node.url.path, inFileViewerRootedAtPath: "") }
        Divider()
        Button("Copy path") { copyNodePath(node) }
        if !AppCleanerProtection.isProtectedPath(node.url) {
            Divider()
            Button("Move to Trash…", role: .destructive) {
                nodeToTrash = node
            }
        }
    }
}
