import AppKit
import QuickLook
import SwiftUI

/// Revamped Disk Space Analyzer inspired by CCleaner for Mac (sidebar cleaning checklist,
/// itemized file lists, persistent bottom action bar) and MacPaw CleanMyMac (Space Lens,
/// Large & Old Files radar, Quick Look preview).
public struct DiskAnalyzerView: View {
    // About 170 pt for the full volume card, 200 pt for fixed detail controls,
    // one 60 pt row/canvas viewport, and the 24 pt section gap.
    private static let expandedSummaryMinimumContentHeight: CGFloat = 460

    @Bindable private var service = DiskAnalyzerService.shared
    @State private var quickLookURL: URL? = nil
    @State private var isConfirmingPurgeLargeFiles: Bool = false
    @State private var pendingLargeFiles: [DiskAnalyzerService.LargeFileSelection]?
    @State private var isConfirmingDeepClean: Bool = false
    @State private var isPreparingDeepClean: Bool = false
    @State private var deepCleanPreparationToken: UUID?
    @State private var pendingDeepCleanSnapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot?
    @State private var nodeToTrash: DiskNode? = nil
    @State private var blockerToForceQuit: (blocker: VolumeBlockerProcess, volume: ExternalVolumeInfo)? = nil
    @State private var selectedTreemapNodeId: String? = nil
    @State private var searchFilter: String = ""
    @State private var cleanerCategory: DiskSidebarItem = .allClean
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Disk Analyzer",
            subtitle: "Explore storage, large files, and caches.",
            tint: UI.diskAccent,
            isFullWidth: true,
            scrollable: false,
            trailing: {
                let isAnalyzing = service.isScanning || service.isScanningLargeFiles || service.isScanningDeepClean
                Button {
                    withAnimation(reduceMotion ? nil : UI.Motion.quick) { service.refreshAnalysis() }
                } label: {
                    HStack(spacing: 5) {
                        if isAnalyzing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("Scan again")
                    }
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(isAnalyzing)
                .actionTooltip(isAnalyzing ? "Reading disk storage…" : "Scan disk storage, large files and deep caches again")
            }
        ) {
            GeometryReader { geometry in
                let feedbackHeight: CGFloat = service.feedbackMessage == nil ? 0 : 48
                let requiredHeight = Self.expandedSummaryMinimumContentHeight + feedbackHeight
                let useCompactSummary = geometry.size.height < requiredHeight
                VStack(spacing: UI.sectionSpacing) {
                    // Dismissible Feedback Banner
                    if let feedback = service.feedbackMessage {
                        feedbackBanner(feedback)
                    }

                    if useCompactSummary {
                        compactVolumeSummary
                    } else {
                        fullVolumeSummary
                    }

                    // Full-width Detail Pane
                    detailColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .animation(reduceMotion ? nil : UI.Motion.quick, value: service.feedbackMessage)
                .animation(reduceMotion ? nil : UI.Motion.quick, value: useCompactSummary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .pageNavigation(selection: service.selectedSubtab.rawValue) {
            PageTabs(label: "Disk Analyzer views", items: [.deepClean, .spaceLens, .largeFiles, .overview],
                     selection: diskTab, title: diskTabTitle)
        }
        .onAppear {
            if service.selectedSubtab == .deepClean { cleanerCategory = service.selectedSidebarItem }
            service.prepareForDisplay()
        }
        .onChange(of: service.selectedSidebarItem) { _, item in
            if isPreparingDeepClean {
                deepCleanPreparationToken = nil
                isPreparingDeepClean = false
            }
            if DiskSidebarItem.cleanerItems.contains(item) { cleanerCategory = item }
            if item == .storageOverview {
                service.refreshHardwareStorage()
            }
        }
        .quickLookPreview($quickLookURL)
        .confirmationDialog(
            "Move selected large files to Trash?",
            isPresented: $isConfirmingPurgeLargeFiles,
            titleVisibility: .visible,
            presenting: pendingLargeFiles
        ) { selection in
            Button("Move to Trash", role: .destructive) {
                pendingLargeFiles = nil
                Task { service.purgeLargeFiles(selection) }
            }
            Button("Cancel", role: .cancel) { pendingLargeFiles = nil }
        } message: { selection in
            let bytes = selection.reduce(0) { $0 + $1.item.bytes }
            Text("Move \(selection.count) large \(selection.count == 1 ? "file" : "files") (\(AppCleanerProtection.formatBytes(bytes))) to macOS Trash? You can restore them from the Trash bin if needed.")
        }
        .confirmationDialog(
            deepCleanConfirmationTitle,
            isPresented: $isConfirmingDeepClean,
            titleVisibility: .visible
        ) {
            Button(deepCleanConfirmationAction, role: .destructive) {
                guard let snapshot = pendingDeepCleanSnapshot else { return }
                deepCleanPreparationToken = nil
                pendingDeepCleanSnapshot = nil
                Task {
                    try? await service.purgeDeepClean(snapshot: snapshot, operations: .live)
                }
            }
            Button("Cancel", role: .cancel) {
                deepCleanPreparationToken = nil
                pendingDeepCleanSnapshot = nil
            }
        } message: {
            Text(deepCleanConfirmationMessage)
        }
        .onChange(of: isConfirmingDeepClean) { _, presented in
            if !presented {
                deepCleanPreparationToken = nil
                pendingDeepCleanSnapshot = nil
            }
        }
        .confirmationDialog(
            "Move \"\(nodeToTrash?.name ?? "Item")\" to Trash?",
            isPresented: Binding(
                get: { nodeToTrash != nil },
                set: { if !$0 { nodeToTrash = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let node = nodeToTrash {
                Button("Move to Trash", role: .destructive) {
                    Task {
                        try? await service.trashNode(node)
                        nodeToTrash = nil
                    }
                }
            }
            Button("Cancel", role: .cancel) { nodeToTrash = nil }
        } message: {
            if let node = nodeToTrash {
                Text("Move \"\(node.name)\" (\(node.formattedSize)) to macOS Trash?")
            }
        }
        .confirmationDialog(
            "Force quit \(blockerToForceQuit?.blocker.name ?? "process")?",
            isPresented: Binding(
                get: { blockerToForceQuit != nil },
                set: { if !$0 { blockerToForceQuit = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = blockerToForceQuit {
                Button("Force quit", role: .destructive) {
                    service.terminateBlocker(pending.blocker, for: pending.volume, force: true)
                    blockerToForceQuit = nil
                }
            }
            Button("Cancel", role: .cancel) { blockerToForceQuit = nil }
        } message: {
            if let pending = blockerToForceQuit {
                Text("Force quit \(pending.blocker.name) (PID \(String(pending.blocker.pid))) so \(pending.volume.name) can eject? Unsaved work in that process will be lost.")
            }
        }
    }

    // MARK: - Feedback Banner

    private func feedbackBanner(_ text: String) -> some View {
        AutoDismissBanner(
            id: "disk.feedback",
            icon: "checkmark.circle.fill",
            tint: UI.lokiGreen,
            message: text
        ) {
            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                service.feedbackMessage = nil
            }
        }
    }

    // MARK: - Top Mode Bar & Volume Summary (Single-Sidebar Layout)

    private var diskTab: Binding<DiskSubtab> {
        Binding(get: { service.selectedSubtab }, set: { tab in
            if tab == .deepClean {
                service.selectedSidebarItem = cleanerCategory
            } else {
                service.selectedSubtab = tab
            }
        })
    }

    private func diskTabTitle(_ tab: DiskSubtab) -> String {
        switch tab {
        case .deepClean: "Cleanup"
        case .spaceLens: "Treemap"
        case .largeFiles: "Large files"
        case .overview: "Storage"
        }
    }

    private var volumeDistributionSegments: [SegmentedDistributionBar.Segment] {
        volumeSectors.filter { $0.bytes > 0 }.map {
            .init(id: $0.category.rawValue, value: Double($0.bytes), color: $0.category.color, label: $0.category.title)
        }
    }

    private var fullVolumeSummary: some View {
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Startup disk", systemImage: "internaldrive").font(UI.cardTitleFont)
                    if service.totalVolumeBytes > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(AppCleanerProtection.formatBytes(service.freeVolumeBytes))
                                .font(UI.leadFont.monospacedDigit())
                            Text("free").font(UI.bodyFont).foregroundStyle(UI.textSecondary)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("000 GB").font(UI.leadFont.monospacedDigit())
                            Text("free").font(UI.bodyFont).foregroundStyle(UI.textSecondary)
                        }
                        .redacted(reason: .placeholder)
                        .accessibilityLabel("Reading disk capacity…")
                    }
                }
                Spacer()
            }
            if service.totalVolumeBytes > 0 {
                SegmentedDistributionBar(segments: volumeDistributionSegments, height: 12)
                wrappingLegend(volumeSectors.filter { $0.bytes > 0 }.map {
                    (id: $0.category.rawValue, color: $0.category.color, label: $0.category.title, bytes: $0.bytes)
                }, dot: 6, spacing: 5, minimum: 170)
                HStack {
                    let percent = Double(service.usedVolumeBytes) / Double(service.totalVolumeBytes) * 100
                    Text(String(format: "%.0f%% used", percent))
                    Spacer()
                    Text("\(AppCleanerProtection.formatBytes(service.usedVolumeBytes)) of \(AppCleanerProtection.formatBytes(service.totalVolumeBytes))")
                }
                .font(UI.captionFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
            }
        }
        .moduleLead()
    }

    private var compactVolumeSummary: some View {
        HStack(spacing: UI.spaceMD) {
            Label("Startup disk", systemImage: "internaldrive")
                .font(UI.cardTitleFont)
                .lineLimit(1)

            Spacer(minLength: UI.spaceSM)

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if service.totalVolumeBytes > 0 {
                    Text(AppCleanerProtection.formatBytes(service.freeVolumeBytes))
                        .font(UI.leadFont.monospacedDigit())
                } else {
                    Text("000 GB")
                        .font(UI.leadFont.monospacedDigit())
                        .redacted(reason: .placeholder)
                }
                Text("free").font(UI.bodyFont).foregroundStyle(UI.textSecondary)
            }
            .accessibilityLabel(service.totalVolumeBytes > 0
                ? "\(AppCleanerProtection.formatBytes(service.freeVolumeBytes)) free"
                : "Reading disk capacity")

            if service.totalVolumeBytes > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    SegmentedDistributionBar(segments: volumeDistributionSegments, height: 7)
                    Text(String(format: "%.0f%% used", Double(service.usedVolumeBytes) / Double(service.totalVolumeBytes) * 100))
                        .font(UI.captionFont.monospacedDigit())
                        .foregroundStyle(UI.textSecondary)
                }
                .frame(maxWidth: 220)
                .accessibilityLabel("Startup disk storage allocation")
            }
        }
        .padding(.horizontal, UI.spaceLG)
        .padding(.vertical, UI.spaceSM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tileSurface()
    }

    /// Legend under a distribution bar: one row when it fits, otherwise wraps
    /// into a grid so names and sizes never truncate.
    private func wrappingLegend(
        _ items: [(id: String, color: Color, label: String, bytes: Int64)],
        dot: CGFloat,
        spacing: CGFloat,
        minimum: CGFloat
    ) -> some View {
        let entries = ForEach(items, id: \.id) { item in
            HStack(spacing: spacing) {
                Circle().fill(item.color).frame(width: dot, height: dot)
                Text(item.label)
                    .font(UI.captionFont)
                    .foregroundStyle(UI.textSecondary)
                Text(AppCleanerProtection.formatBytes(item.bytes))
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textTertiary)
            }
            .lineLimit(1)
            .fixedSize()
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                entries
                Spacer(minLength: 0)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 6) {
                entries
            }
        }
    }

    private var volumeSectors: [StorageSector] {
        guard service.totalVolumeBytes > 0 else { return service.sectors }
        let total = Double(service.totalVolumeBytes)
        if !service.sectors.isEmpty {
            // Sectors come from the last full scan (or its cache); free space is read live.
            // Show the live figure so the legend matches the headline, and let
            // "System and other" absorb the change so the bar still adds up.
            let stale = service.sectors.first { $0.category == .freeSpace }?.bytes ?? service.freeVolumeBytes
            let drift = stale - service.freeVolumeBytes
            return service.sectors.map { sector in
                switch sector.category {
                case .freeSpace:
                    StorageSector(category: .freeSpace, bytes: service.freeVolumeBytes, percentage: Double(service.freeVolumeBytes) / total)
                case .systemOther:
                    StorageSector(category: .systemOther, bytes: max(0, sector.bytes + drift), percentage: Double(max(0, sector.bytes + drift)) / total)
                default: sector
                }
            }
        }
        return [
            StorageSector(category: .systemOther, bytes: service.usedVolumeBytes, percentage: Double(service.usedVolumeBytes) / total),
            StorageSector(category: .freeSpace, bytes: service.freeVolumeBytes, percentage: Double(service.freeVolumeBytes) / total)
        ]
    }

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var detailColumn: some View {
        switch service.selectedSidebarItem {
        case .allClean, .developerCaches, .packageManagers, .systemLogs, .trash:
            cleanerDetailPane
        case .spaceLens, .treemap:
            spaceLensDetailPane
        case .largeFiles:
            largeFilesDetailPane
        case .storageOverview:
            storageOverviewDetailPane
        }
    }

    // MARK: - Detail: Cleaner (CCleaner / Mole Style)

    private var visibleCleanItems: [DeepCleanItem] {
        DiskAnalyzerService.deepCleanItems(service.deepCleanItems, for: service.selectedSidebarItem)
    }

    private var visibleDeepCleanIDs: Set<UUID> {
        Set(visibleCleanItems.map(\.id))
    }

    private var visibleSelectedDeepCleanItems: [DeepCleanItem] {
        visibleCleanItems.filter(\.isSelected)
    }

    private struct DeepCleanConfirmationCopy {
        let title: String
        let action: String
        let message: String

        init(items: [DeepCleanItem]) {
            let includesTrash = items.contains { $0.group == .trash }
            let includesCache = items.contains { $0.group != .trash }
            let cacheItems = items.filter { $0.group != .trash }
            let cacheBytes = cacheItems.reduce(Int64(0)) { $0 + $1.bytes }

            if includesTrash && !includesCache {
                title = "Empty selected Trash contents?"
                action = "Empty Trash permanently"
                message = "Permanently delete the selected contents of macOS Trash. This cannot be undone."
            } else if includesTrash {
                title = "Clean selected items and empty Trash?"
                action = "Clean and empty Trash"
                message = "Permanently delete the selected Trash contents first, then move \(cacheItems.count) selected cache item\(cacheItems.count == 1 ? "" : "s") (\(AppCleanerProtection.formatBytes(cacheBytes))) to Trash. The Trash deletion cannot be undone."
            } else {
                title = "Move selected items to Trash?"
                action = "Move to Trash"
                message = "Move \(cacheItems.count) selected cache item\(cacheItems.count == 1 ? "" : "s") (\(AppCleanerProtection.formatBytes(cacheBytes))) to macOS Trash. You can restore them from the Trash bin."
            }
        }
    }

    private var deepCleanConfirmationCopy: DeepCleanConfirmationCopy {
        DeepCleanConfirmationCopy(items: pendingDeepCleanSnapshot?.items ?? [])
    }

    private var deepCleanConfirmationTitle: String { deepCleanConfirmationCopy.title }
    private var deepCleanConfirmationAction: String { deepCleanConfirmationCopy.action }
    private var deepCleanConfirmationMessage: String { deepCleanConfirmationCopy.message }

    private var cleanerDetailPane: some View {
        let items = visibleCleanItems
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Category", selection: $service.selectedSidebarItem) {
                        ForEach(DiskSidebarItem.cleanerItems) { item in
                            let bytes = service.bytes(for: item)
                            Text(bytes > 0 ? "\(item.rawValue) · \(AppCleanerProtection.formatBytes(bytes))" : item.rawValue)
                                .tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                    .actionTooltip("Choose a cleanup category")
                    Text(cleanerExplanation)
                        .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    if service.isScanningDeepClean && items.isEmpty {
                        Group {
                            Text("000 GB").font(UI.titleFont.monospacedDigit())
                            Text("00 items").font(UI.captionFont).foregroundStyle(UI.textSecondary)
                        }
                        .redacted(reason: .placeholder)
                    } else {
                        Text(AppCleanerProtection.formatBytes(total))
                            .font(UI.titleFont.monospacedDigit())
                        Text("\(items.count) items").font(UI.captionFont).foregroundStyle(UI.textSecondary)
                    }
                }
            }
            PanelDivider()

            // Full-Height Table of Items
            if items.isEmpty {
                if service.isScanningDeepClean {
                    LoadingRow("Reading caches and build outputs…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: UI.spaceMD) {
                            Label("No cleanup items found in this category", systemImage: "checkmark.circle")
                                .font(UI.cardTitleFont)
                            let allocated = service.sectors.filter { $0.category != .freeSpace && $0.bytes > 0 }
                                .sorted { $0.bytes > $1.bytes }
                            if !allocated.isEmpty {
                                Text("Largest storage categories").font(UI.captionFont).foregroundStyle(UI.textSecondary)
                                ForEach(allocated.prefix(3)) { sector in
                                    storageShareRow(sector)
                                }
                            }
                            Button("Explore storage") { service.selectedSubtab = .overview }
                                .buttonStyle(PanelButtonStyle())
                                .actionTooltip("Show storage allocation and connected disks")
                        }
                        .padding(.vertical, UI.spaceSM)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: UI.spaceSM) {
                        ForEach(DeepCleanGroup.allCases) { group in
                            let entries = items.filter { $0.group == group }.sorted {
                                $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes
                            }
                            if !entries.isEmpty {
                                let bytes = entries.reduce(Int64(0)) { $0 + $1.bytes }
                                HStack {
                                    Label(group.title, systemImage: group.symbolName).font(UI.cardTitleFont)
                                    Spacer()
                                    Text(AppCleanerProtection.formatBytes(bytes)).font(UI.captionFont.monospacedDigit())
                                }
                                if total > 0 && service.selectedSidebarItem == .allClean {
                                    ProgressView(value: Double(bytes), total: Double(total))
                                        .progressViewStyle(.linear).tint(UI.diskAccent)
                                        .accessibilityLabel("Share of cleanup results")
                                }
                                ForEach(entries) { item in
                                    cleanerItemRow(item)
                                    if item.id != entries.last?.id { PanelDivider(inset: 34) }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: .infinity)
            }

            Divider()

            // Persistent Bottom Action Bar
            HStack(spacing: 10) {
                Button("Select all") {
                    service.selectAllDeepClean(true, ids: visibleDeepCleanIDs)
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(visibleCleanItems.isEmpty)
                .actionTooltip("Select every listed item", enabled: !visibleCleanItems.isEmpty)

                Button("Deselect all") {
                    service.selectAllDeepClean(false, ids: visibleDeepCleanIDs)
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(visibleCleanItems.isEmpty)
                .actionTooltip("Clear the selection", enabled: !visibleCleanItems.isEmpty)

                Spacer()

                let selectedItems = visibleSelectedDeepCleanItems
                let selectedCount = selectedItems.count
                let selectedBytes = selectedItems.reduce(Int64(0)) { $0 + $1.bytes }
                if selectedCount > 0 {
                    Text("\(selectedCount) of \(items.count) items selected (\(AppCleanerProtection.formatBytes(selectedBytes)))")
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textPrimary)

                    Button {
                        guard !isPreparingDeepClean else { return }
                        isPreparingDeepClean = true
                        let preparationToken = UUID()
                        deepCleanPreparationToken = preparationToken
                        Task {
                            let snapshot = await service.snapshotDeepCleanSelection(selectedItems)
                            guard deepCleanPreparationToken == preparationToken else { return }
                            isPreparingDeepClean = false
                            guard !snapshot.items.isEmpty else { return }
                            pendingDeepCleanSnapshot = snapshot
                            isConfirmingDeepClean = true
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text(isPreparingDeepClean ? "Preparing…" : (selectedItems.contains { $0.group == .trash } ? "Review Trash cleanup" : "Move selected (\(AppCleanerProtection.formatBytes(selectedBytes)))"))
                        }
                    }
                    .buttonStyle(PanelButtonStyle(isPrimary: true))
                    .disabled(isPreparingDeepClean)
                    .actionTooltip(selectedItems.contains { $0.group == .trash } ? "Review emptying the selected Trash items for good" : "Review and move the selected items to the Trash", enabled: !isPreparingDeepClean)
                } else {
                    let totalBytes = items.reduce(0) { $0 + $1.bytes }
                    Text("0 selected · \(items.count) items (\(AppCleanerProtection.formatBytes(totalBytes)))")
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textTertiary)

                    Button {
                        // Inactive
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text("Clean selected")
                        }
                    }
                    .buttonStyle(PanelButtonStyle())
                    .disabled(true)
                    .actionTooltip("Select items to clean them")
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var cleanerExplanation: String {
        switch service.selectedSidebarItem {
        case .allClean:
            return "All safe-to-remove build artifacts, package manager caches, and diagnostic crash logs."
        case .developerCaches:
            return "Xcode DerivedData, Archives, CoreSimulator caches, node_modules, and Rust target/ build outputs."
        case .packageManagers:
            return "Homebrew download bottle caches, npm package tarballs, Yarn stores, and Cargo crates."
        case .systemLogs:
            return "Historical application crash reports, diagnostic traces, and user application caches."
        case .trash:
            return "Files currently waiting in macOS Trash to be permanently emptied."
        default:
            return ""
        }
    }

    private func cleanerItemRow(_ item: DeepCleanItem) -> some View {
        HStack(spacing: 10) {
            Button {
                service.toggleDeepCleanSelection(id: item.id)
            } label: {
                Image(systemName: item.isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(item.isSelected ? UI.diskAccent : UI.textTertiary)
            }
            .buttonStyle(.plain)
            .actionTooltip(item.isSelected ? "Deselect \(item.name)" : "Select \(item.name)")

            Image(systemName: item.group.symbolName)
                .font(.system(size: 13))
                .foregroundStyle(UI.diskAccent)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(UI.bodyMediumFont)
                        .foregroundStyle(UI.textPrimary)

                }
                Text(item.explanation)
                    .font(.system(size: 10))
                    .foregroundStyle(UI.textSecondary)
                    .lineLimit(1)
                Text(item.displayPath)
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textTertiary)
                    .lineLimit(1)
            }

            Spacer()

            Text(item.sizeFormatted)
                .font(UI.monoFont)
                .foregroundStyle(UI.textSecondary)

            ActionIconButton(
                id: "reveal-deep-\(item.id.uuidString)",
                symbol: "folder",
                label: "Show in Finder"
            ) {
                NSWorkspace.shared.selectFile(item.url.path, inFileViewerRootedAtPath: "")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Detail: Space Lens (CleanMyMac Space Lens style)

    private var spaceLensDetailPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header Bar
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.3x3.topleft.filled")
                            .font(.system(size: 15))
                            .foregroundStyle(UI.diskAccent)
                        Text("Space Lens and treemap")
                            .font(.system(size: 15, weight: .semibold))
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
                                .padding(4)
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
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(UI.surfaceRaised.opacity(0.4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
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
            .padding(.top, 4)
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
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
            )
            .padding(.bottom, 4)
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
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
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
        .padding(.horizontal, 8)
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

    // MARK: - Detail: Large & Old Files (CleanMyMac style)

    private var largeFilesDetailPane: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            // Header Bar
            HStack(alignment: .top, spacing: 12) {
                ModuleSection("Large and old files", symbol: "doc.badge.gearshape") {
                    Text("Big archives, disk images, videos and old downloads.")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textSecondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    let totalLargeBytes = service.filteredLargeFiles.reduce(0) { $0 + $1.bytes }
                    Text(AppCleanerProtection.formatBytes(totalLargeBytes))
                        .font(UI.titleFont.monospacedDigit())
                        .foregroundStyle(UI.textPrimary)
                    Text("\(service.filteredLargeFiles.count) files matching")
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textTertiary)
                }
            }
            .padding(.bottom, 2)

            // Filter Bar (Non-overlapping native dropdown pills)
            HStack(spacing: 8) {
                // Size Filter Menu
                LokiDropdownPill(service.largeFileSizeFilter.rawValue) {
                    ForEach(LargeFileSizeFilter.allCases) { filter in
                        Button {
                            service.largeFileSizeFilter = filter
                        } label: {
                            HStack {
                                Text(filter.rawValue)
                                if service.largeFileSizeFilter == filter {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                .fixedSize()
                .actionTooltip("Filter files by size")

                // Kind Filter Menu
                LokiDropdownPill(service.largeFileKindFilter?.title ?? "Any kind") {
                    Button("Any kind") { service.largeFileKindFilter = nil }
                    ForEach(LargeFileKind.allCases) { kind in
                        Button {
                            service.largeFileKindFilter = kind
                        } label: {
                            HStack {
                                Image(systemName: kind.symbolName)
                                Text(kind.title)
                                if service.largeFileKindFilter == kind {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                .fixedSize()
                .actionTooltip("Filter files by kind")

                // Age Filter Menu
                LokiDropdownPill(service.largeFileAgeFilter.rawValue) {
                    ForEach(LargeFileAgeFilter.allCases) { age in
                        Button {
                            service.largeFileAgeFilter = age
                        } label: {
                            HStack {
                                Text(age.rawValue)
                                if service.largeFileAgeFilter == age {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                .fixedSize()
                .actionTooltip("Filter files by age")

                Spacer()
            }
            .padding(.bottom, 2)

            largeFilesDistribution

            if service.filteredLargeFiles.isEmpty {
                if service.isScanningLargeFiles {
                    LoadingRow("Reading large files in your folders…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 8) {
                        Text("No matching large files found")
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textTertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                // Only nonempty results need the outlined, scrollable row container.
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let items = Array(service.filteredLargeFiles.enumerated())
                        ForEach(items, id: \.element.id) { index, item in
                            largeFileRow(item)

                            if index < items.count - 1 {
                                PanelDivider(inset: 36)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
                    .tileSurface()
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: .infinity)
                .layoutPriority(1)
            }

            PanelDivider()

            // Persistent Bottom Action Bar
            HStack(spacing: 10) {
                if service.selectedLargeFilesCount < service.filteredLargeFiles.count {
                    Button("Select all") {
                        service.selectAllLargeFiles(true)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Select every listed file")
                }

                if service.selectedLargeFilesCount > 0 {
                    Button("Deselect all") {
                        service.selectAllLargeFiles(false)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Clear the selection")
                }

                Spacer()

                if service.selectedLargeFilesCount > 0 {
                    Text("\(service.selectedLargeFilesCount) of \(service.filteredLargeFiles.count) files selected (\(AppCleanerProtection.formatBytes(service.selectedLargeFilesBytes)))")
                        .font(UI.captionFont)
                        .foregroundStyle(UI.textPrimary)

                    Button {
                        let selection = service.snapshotSelectedLargeFiles()
                        guard !selection.isEmpty else { return }
                        pendingLargeFiles = selection
                        isConfirmingPurgeLargeFiles = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "trash")
                            Text("Move selected to Trash (\(AppCleanerProtection.formatBytes(service.selectedLargeFilesBytes)))")
                        }
                    }
                    .buttonStyle(PanelButtonStyle(isDestructive: true))
                    .actionTooltip("Move the selected files to the Trash")
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var largeFilesDistribution: some View {
        if !service.largeFiles.isEmpty {
            let kindGroups = Dictionary(grouping: service.largeFiles, by: \.kind)
            let segments = LargeFileKind.allCases.compactMap { kind -> SegmentedDistributionBar.Segment? in
                guard let items = kindGroups[kind], !items.isEmpty else { return nil }
                let bytes = items.reduce(0) { $0 + $1.bytes }
                return SegmentedDistributionBar.Segment(
                    id: kind.rawValue,
                    value: Double(bytes),
                    color: kindColor(for: kind),
                    label: kind.title
                )
            }

            if !segments.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SegmentedDistributionBar(segments: segments, height: 4)
                    wrappingLegend(segments.map { (id: $0.id, color: $0.color, label: $0.label, bytes: Int64($0.value)) }, dot: 5, spacing: 4, minimum: 150)
                }
                .padding(.horizontal, UI.spaceMD)
                .padding(.vertical, UI.spaceSM)
            }
        }
    }

    private func largeFileRow(_ item: LargeFileItem) -> some View {
        HStack(spacing: 10) {
            Button {
                service.toggleLargeFileSelection(id: item.id)
            } label: {
                Image(systemName: item.isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(item.isSelected ? UI.diskAccent : UI.textTertiary)
            }
            .buttonStyle(.plain)
            .actionTooltip(item.isSelected ? "Deselect \(item.name)" : "Select \(item.name)")

            Image(systemName: item.kind.symbolName)
                .font(.system(size: 14))
                .foregroundStyle(kindColor(for: item.kind))
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(UI.bodyFont)
                    .foregroundStyle(UI.textPrimary)
                    .lineLimit(1)
                Text(item.displayPath)
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textTertiary)
                    .lineLimit(1)
            }

            Spacer()

            // The kind in words as well as the icon tint (colour alone isn't enough); plain text, no chip.
            Text(item.kind.title)
                .font(UI.captionFont)
                .foregroundStyle(UI.textTertiary)
                .lineLimit(1)

            Text(item.ageFormatted)
                .font(UI.captionFont.monospacedDigit())
                .foregroundStyle(UI.textTertiary)
                .frame(width: 95, alignment: .trailing)

            Text(item.sizeFormatted)
                .font(UI.monoFont)
                .foregroundStyle(item.bytes >= 1_073_741_824 ? UI.textPrimary : UI.textSecondary)
                .frame(width: 80, alignment: .trailing)

            HStack(spacing: 2) {
                ActionIconButton(
                    id: "ql-large-\(item.id.uuidString)",
                    symbol: "eye",
                    label: "Quick Look"
                ) {
                    quickLookURL = item.url
                }

                ActionIconButton(
                    id: "reveal-large-\(item.id.uuidString)",
                    symbol: "folder",
                    label: "Show in Finder"
                ) {
                    NSWorkspace.shared.selectFile(item.url.path, inFileViewerRootedAtPath: "")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Detail: Storage Overview

    private var storageOverviewDetailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: UI.spaceLG) {
                let sectors = volumeSectors

                OverviewColumns(primaryFraction: 0.50) {
                    SectionCard(title: "Storage allocation", symbol: "chart.bar.fill") {
                        if sectors.isEmpty {
                            LoadingRow("Reading volume sizes…")
                        } else {
                            GlassyDonutChart(
                                slices: sectors.map { sector in
                                    .init(id: sector.category.rawValue, value: Double(sector.bytes),
                                          color: sector.category.color, label: sector.category.title)
                                },
                                centerValue: AppCleanerProtection.formatBytes(service.usedVolumeBytes),
                                centerLabel: "Used",
                                strokeWidth: 18
                            )
                            .frame(width: 155, height: 155)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, UI.spaceSM)
                        }
                    }
                } secondary: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Storage by category")
                            .font(UI.cardTitleFont).accessibilityAddTraits(.isHeader)
                        ForEach(sectors.sorted { $0.bytes > $1.bytes }) { sector in
                            storageShareRow(sector)
                        }
                    }
                    .padding(.vertical, UI.spaceSM)
                }

                OverviewColumns {
                    ssdHealthCard
                } secondary: {
                    externalDrivesCard
                }

                SectionCard(title: "Volume details", symbol: "internaldrive") {
                    VStack(alignment: .leading, spacing: 8) {
                        infoRow(label: "Volume name", value: "Macintosh HD")
                        Divider()
                        infoRow(label: "File system", value: "APFS (Apple File System)")
                        Divider()
                        infoRow(label: "Total capacity", value: AppCleanerProtection.formatBytes(service.totalVolumeBytes))
                        Divider()
                        infoRow(label: "Used space", value: "\(AppCleanerProtection.formatBytes(service.usedVolumeBytes)) (\(String(format: "%.1f%%", service.totalVolumeBytes > 0 ? Double(service.usedVolumeBytes) / Double(service.totalVolumeBytes) * 100 : 0)))")
                        Divider()
                        infoRow(label: "Available space", value: AppCleanerProtection.formatBytes(service.freeVolumeBytes))
                    }
                }
            }
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func storageShareRow(_ sector: StorageSector) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(service.sectors.isEmpty && sector.category == .systemOther ? "Used space" : sector.category.title)
                Spacer()
                Text(AppCleanerProtection.formatBytes(sector.bytes)).monospacedDigit()
            }
            .font(UI.secondaryFont)
            if service.totalVolumeBytes > 0 {
                ProgressView(value: Double(min(service.totalVolumeBytes, sector.bytes)), total: Double(service.totalVolumeBytes))
                    .progressViewStyle(.linear).tint(sector.category.color).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func kindColor(for kind: LargeFileKind) -> Color {
        switch kind {
        case .archive: return .orange
        case .diskImage: return .blue
        case .media: return .purple
        case .audio: return .pink
        case .document: return .green
        case .other: return .gray
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        MetricReadout(
            label: label,
            value: value,
            valueFont: UI.monoFont.monospacedDigit(),
            minimumGap: 0,
            verticalPadding: 2
        )
    }

    // MARK: - SSD Health & External Drives

    @ViewBuilder
    private var ssdHealthCard: some View {
        SectionCard(title: "SSD health", symbol: "checkmark.shield", fillHeight: true) {
            if let health = service.nvmeHealth {
                if health.isAvailable {
                    let wear = health.wearPercentUsed
                    let remaining = wear.map { max(0, min(100, 100 - $0)) }
                    let lifeTint: Color = {
                        guard let wear else { return UI.diskAccent }
                        if wear >= 80 { return UI.stateError }
                        if wear >= 50 { return UI.caffeinateAccent }
                        return UI.lokiGreen
                    }()

                    VStack(alignment: .leading, spacing: UI.spaceMD) {
                        HStack(spacing: UI.spaceLG) {
                            if let remaining {
                                RadialSemiGauge(
                                    value: Double(remaining) / 100.0,
                                    title: "Health",
                                    formattedValue: "\(remaining)%",
                                    tint: lifeTint
                                )
                                .accessibilityLabel("Drive health \(remaining) percent remaining")
                            } else {
                                Text("Not reported")
                                    .font(UI.secondaryFont)
                                    .foregroundStyle(UI.textSecondary)
                                    .frame(width: 68, height: 68)
                                    .multilineTextAlignment(.center)
                                    .accessibilityLabel("Drive health not reported")
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text(wear.map { "Estimated life remaining · \($0)% wear used" } ?? "Internal flash health")
                                    .font(UI.cardTitleFont)
                                    .foregroundStyle(UI.textPrimary)

                                HStack(spacing: 8) {
                                    if let temp = health.temperatureCelsius {
                                        Label("\(temp) °C", systemImage: "thermometer.medium")
                                            .font(UI.captionFont.monospacedDigit())
                                            .foregroundStyle(temp >= 65 ? UI.caffeinateAccent : UI.textSecondary)
                                    }
                                    if let errors = health.mediaErrors {
                                        Label(
                                            errors == 0 ? "0 media errors" : "\(errors) media errors",
                                            systemImage: errors == 0 ? "checkmark.shield" : "exclamationmark.triangle"
                                        )
                                        .font(UI.captionFont.monospacedDigit())
                                        .foregroundStyle(errors == 0 ? UI.lokiGreen : UI.stateError)
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            if let written = health.totalBytesWritten {
                                infoRow(label: "Data written", value: formatStorageVolume(written))
                                PanelDivider()
                            }
                            if let read = health.totalBytesRead {
                                infoRow(label: "Data read", value: formatStorageVolume(read))
                                PanelDivider()
                            }
                            if let hours = health.powerOnHours {
                                infoRow(label: "Power-on hours", value: "\(formatInteger(hours)) hr")
                                PanelDivider()
                            }
                            if let shutdowns = health.unsafeShutdowns {
                                infoRow(label: "Unsafe shutdowns", value: formatInteger(shutdowns))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .insetWell()
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 16))
                                .foregroundStyle(UI.textSecondary)
                            Text("Drive health details aren't available")
                                .font(UI.cardTitleFont)
                                .foregroundStyle(UI.textPrimary)
                        }
                        Text("This Mac doesn't expose internal flash wear and lifetime counters to standard apps.")
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 8)
                }
            } else {
                LoadingRow("Reading drive health…")
                    .padding(.vertical, 12)
            }
        }
    }

    @ViewBuilder
    private var externalDrivesCard: some View {
        SectionCard(title: "External drives", symbol: "externaldrive", fillHeight: true) {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                HStack {
                    Text(service.externalVolumes.isEmpty
                         ? "No external drives or disk images mounted"
                         : "\(service.externalVolumes.count) mounted")
                        .font(UI.secondaryFont.monospacedDigit())
                        .foregroundStyle(UI.textSecondary)
                    Spacer()
                    ActionIconButton(
                        id: "disk.drives.refresh",
                        symbol: "arrow.clockwise",
                        label: "Refresh mounted external drives",
                        isLoading: service.isRefreshingHardwareStorage
                    ) {
                        service.refreshHardwareStorage()
                    }
                }

                if service.externalVolumes.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "externaldrive")
                            .font(.system(size: 15))
                            .foregroundStyle(UI.textTertiary)
                        Text("Plug in a USB drive, SD card, or mount a disk image to inspect space or safely eject it here.")
                            .font(UI.secondaryFont)
                            .foregroundStyle(UI.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 6)
                } else {
                    VStack(spacing: 10) {
                        ForEach(service.externalVolumes) { volume in
                            externalVolumeRow(volume)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func externalVolumeRow(_ volume: ExternalVolumeInfo) -> some View {
        let used = max(0, volume.totalBytes - volume.freeBytes)
        let ratio: Double = volume.totalBytes > 0 ? min(1, max(0, Double(used) / Double(volume.totalBytes))) : 0
        let isEjecting = service.ejectingVolumeIds.contains(volume.id)
        let issue = service.ejectBlockersByVolume[volume.id]

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: volume.isDiskImage ? "opticaldiscdrive" : "externaldrive.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(UI.diskAccent)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(volume.name)
                            .font(UI.bodyMediumFont)
                            .foregroundStyle(UI.textPrimary)
                            .lineLimit(1)
                            .help(volume.url.path)

                        BadgePill(volume.isDiskImage ? "Disk image" : (volume.isExternal ? "External" : "Removable"))
                    }

                    Text("\(AppCleanerProtection.formatBytes(volume.freeBytes)) free of \(AppCleanerProtection.formatBytes(volume.totalBytes))")
                        .font(UI.captionFont.monospacedDigit())
                        .foregroundStyle(UI.textSecondary)
                }

                Spacer(minLength: 8)

                ActionIconButton(
                    id: "disk.drive.finder.\(volume.id)",
                    symbol: "folder",
                    label: "Reveal \(volume.name) in Finder"
                ) {
                    NSWorkspace.shared.activateFileViewerSelecting([volume.url])
                }

                Button {
                    Task { await service.ejectVolume(volume) }
                } label: {
                    HStack(spacing: 5) {
                        if isEjecting {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "eject.fill")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(isEjecting ? "Ejecting…" : "Eject")
                    }
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(isEjecting)
                .actionTooltip("Safely unmount and eject \(volume.name)")
                .accessibilityLabel("Eject \(volume.name)")
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(UI.surfaceInset)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(ratio > 0.9 ? UI.caffeinateAccent : UI.diskAccent)
                        .frame(width: max(volume.totalBytes > 0 ? 4 : 0, geo.size.width * ratio))
                }
            }
            .frame(height: 5)

            if let issue {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(UI.caffeinateAccent)
                        Text(issue.blockers.isEmpty ? issue.errorDescription : "In use by \(issue.blockers.count) \(issue.blockers.count == 1 ? "process" : "processes")")
                            .font(UI.captionFont)
                            .foregroundStyle(UI.textPrimary)
                            .lineLimit(2)
                        Spacer()
                        Button("Retry eject") {
                            Task { await service.ejectVolume(volume) }
                        }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(isEjecting)
                        .actionTooltip("Try ejecting \(volume.name) again")
                    }

                    ForEach(issue.blockers) { blocker in
                        HStack(spacing: 8) {
                            blockerIcon(for: blocker)

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(blocker.name)
                                        .font(UI.captionFont)
                                        .foregroundStyle(UI.textPrimary)
                                        .lineLimit(1)
                                    Text("PID \(String(blocker.pid))")
                                        .font(UI.monoFont.monospacedDigit())
                                        .foregroundStyle(UI.textTertiary)
                                }
                                if let openPath = blocker.openFilePath {
                                    Text(openPath)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(UI.textSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(openPath)
                                }
                            }

                            Spacer(minLength: 4)

                            if let openPath = blocker.openFilePath {
                                ActionIconButton(
                                    id: "disk.blocker.reveal.\(blocker.pid)",
                                    symbol: "magnifyingglass",
                                    label: "Reveal open file in Finder"
                                ) {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: openPath)])
                                }
                            }

                            Button("Quit") {
                                service.terminateBlocker(blocker, for: volume, force: false)
                            }
                            .buttonStyle(PanelButtonStyle())
                            .actionTooltip("Ask \(blocker.name) to quit")

                            ActionIconButton(
                                id: "disk.blocker.force.\(blocker.pid)",
                                symbol: "bolt.slash",
                                label: "Force quit \(blocker.name)",
                                tint: UI.stateError,
                                isDestructive: true
                            ) {
                                blockerToForceQuit = (blocker, volume)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .padding(8)
                .insetWell()
            }
        }
        .padding(10)
        .insetWell()
    }

    @ViewBuilder
    private func blockerIcon(for blocker: VolumeBlockerProcess) -> some View {
        if let appURL = NSRunningApplication(processIdentifier: blocker.pid)?.bundleURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
        } else if let iconURL = blocker.iconURL, let img = NSImage(contentsOf: iconURL) {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: 12))
                .foregroundStyle(UI.textSecondary)
                .frame(width: 16, height: 16)
        }
    }

    private func formatStorageVolume(_ bytes: UInt64) -> String {
        let tb = Double(bytes) / 1_000_000_000_000.0
        if tb >= 1.0 {
            return String(format: "%.2f TB", tb)
        }
        return AppCleanerProtection.formatBytes(Int64(clamping: bytes))
    }

    private func formatInteger(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    private func copyNodePath(_ node: DiskNode) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(node.url.path, forType: .string)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
