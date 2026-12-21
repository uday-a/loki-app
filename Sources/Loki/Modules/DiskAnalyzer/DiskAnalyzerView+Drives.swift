import AppKit
import QuickLook
import SwiftUI

extension DiskAnalyzerView {
    // MARK: - SSD Health & External Drives

    @ViewBuilder
    var ssdHealthCard: some View {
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
                        .padding(.vertical, UI.spaceSM)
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
                    .padding(.vertical, UI.spaceSM)
                }
            } else {
                LoadingRow("Reading drive health…")
                    .padding(.vertical, UI.spaceMD)
            }
        }
    }

    @ViewBuilder
    var externalDrivesCard: some View {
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
                .padding(UI.spaceSM)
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

    func copyNodePath(_ node: DiskNode) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(node.url.path, forType: .string)
    }
}
