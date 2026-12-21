import AppKit
import QuickLook
import SwiftUI

extension DiskAnalyzerView {
    // MARK: - Detail: Large & Old Files (CleanMyMac style)

    var largeFilesDetailPane: some View {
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
                    .padding(.bottom, UI.spaceSM)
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
            .padding(.top, UI.spaceXS)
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
}
