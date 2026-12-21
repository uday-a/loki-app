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

    @Bindable var service = DiskAnalyzerService.shared
    @State var quickLookURL: URL? = nil
    @State var isConfirmingPurgeLargeFiles: Bool = false
    @State var pendingLargeFiles: [DiskAnalyzerService.LargeFileSelection]?
    @State private var isConfirmingDeepClean: Bool = false
    @State private var isPreparingDeepClean: Bool = false
    @State private var deepCleanPreparationToken: UUID?
    @State private var pendingDeepCleanSnapshot: DiskAnalyzerService.DeepCleanSelectionSnapshot?
    @State var nodeToTrash: DiskNode? = nil
    @State var blockerToForceQuit: (blocker: VolumeBlockerProcess, volume: ExternalVolumeInfo)? = nil
    @State var selectedTreemapNodeId: String? = nil
    @State private var searchFilter: String = ""
    @State private var cleanerCategory: DiskSidebarItem = .allClean
    @Environment(\.accessibilityReduceMotion) var reduceMotion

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
                    await service.purgeDeepClean(snapshot: snapshot, operations: .live)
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
    func wrappingLegend(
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
                    .padding(.bottom, UI.spaceSM)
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
            .padding(.top, UI.spaceXS)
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
            .padding(.bottom, UI.spaceLG)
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

    func kindColor(for kind: LargeFileKind) -> Color {
        switch kind {
        case .archive: return .orange
        case .diskImage: return .blue
        case .media: return .purple
        case .audio: return .pink
        case .document: return .green
        case .other: return .gray
        }
    }

    func infoRow(label: String, value: String) -> some View {
        MetricReadout(
            label: label,
            value: value,
            valueFont: UI.monoFont.monospacedDigit(),
            minimumGap: 0,
            verticalPadding: 2
        )
    }

}

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
