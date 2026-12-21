import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension AppCleanerView {
    // MARK: - Leftover Debris Subtab

    var leftoversView: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            if service.orphanedAppsCount == 0 {
                // Pristine Clean State
                SectionCard {
                    VStack(spacing: 16) {
                        ZStack {
                            Circle()
                                .fill(UI.lokiGreen.opacity(0.12))
                                .frame(width: 68, height: 68)
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(UI.lokiGreen)
                        }

                        VStack(spacing: 4) {
                            Text("No leftovers found")
                                .font(UI.cardTitleFont)
                                .foregroundStyle(UI.textPrimary)
                            Text("No orphaned caches, container folders, or preference files were found from deleted applications.")
                                .font(UI.secondaryFont)
                                .foregroundStyle(UI.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }
            } else {
                SectionCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(AppCleanerProtection.formatBytes(service.orphanedBytes))
                                .font(UI.leadFont.monospacedDigit())
                            Text("Leftovers from \(service.orphanedAppsCount) removed apps")
                                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        }
                        Spacer()
                        Button {
                            pendingLeftoverSnapshots = service.apps.filter(\.isOrphaned)
                            isConfirmingCleanAllLeftovers = true
                        } label: {
                            Label("Clean all leftovers…", systemImage: "trash")
                        }
                        .buttonStyle(PanelButtonStyle(isDestructive: true))
                        .actionTooltip("Review moving all leftover files to Trash")
                    }
                }

                // Leftover Items List (Clean macOS Grouped List)
                SectionCard(title: "Removed apps", symbol: "app.dashed") {
                    // Lazy: a Mac can have 1,000+ removed-app clusters; eager rows froze the window ~10 s.
                    LazyVStack(spacing: 0) {
                        let orphans = Array(service.apps.filter(\.isOrphaned).enumerated())
                        ForEach(orphans, id: \.element.id) { index, orphan in
                            HStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(UI.cleanerAccent)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(orphan.name)
                                        .font(UI.cardTitleFont)
                                        .foregroundStyle(UI.textPrimary)
                                    Text(orphan.residuals.first?.displayPath ?? orphan.id)
                                        .font(UI.monoFont)
                                        .foregroundStyle(UI.textTertiary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Text(AppCleanerProtection.formatBytes(orphan.totalBytes))
                                    .font(UI.monoFont)
                                    .foregroundStyle(UI.textPrimary)

                                InlineConfirmDeleteButton(
                                    id: "cleaner.orphan.\(orphan.id).\(service.appsRevision)",
                                    symbol: "trash",
                                    tooltip: "Move leftover cluster to Trash",
                                    confirmLabel: "Move to Trash",
                                    confirmTooltip: "Confirm moving \(orphan.name) leftovers to Trash"
                                ) {
                                    Task {
                                        await service.moveToTrash(appId: orphan.id, expectedApp: orphan)
                                    }
                                }
                                .disabled(service.isTrashing)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)

                            if index < orphans.count - 1 {
                                Divider()
                                    .padding(.leading, 32)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                            .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
                    )
                }
            }
        }
    }

    var emptySelectionCard: some View {
        SectionCard {
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(UI.surfaceInset)
                        .frame(width: 68, height: 68)
                    Image(systemName: "app.badge")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(UI.textTertiary)
                }
                VStack(spacing: 5) {
                    let hasInstalled = service.apps.contains { !$0.isOrphaned }
                    Text(service.isScanning ? "Reading installed apps…" : hasInstalled ? "No matching apps" : "No installed apps found")
                        .font(UI.cardTitleFont)
                        .foregroundStyle(UI.textPrimary)
                    Text(service.isScanning
                         ? "App storage and maintenance controls appear when the inventory is ready."
                         : hasInstalled
                         ? "Clear the search or choose another filter to see app details."
                         : "Use Scan again to check your Applications folders.")
                        .font(UI.secondaryFont)
                        .foregroundStyle(UI.textTertiary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 72)
        }
    }

    func appIcon(for url: URL, size: CGFloat) -> some View {
        let icon: NSImage = {
            if url.pathExtension == "icns", let img = NSImage(contentsOf: url) {
                return img
            }
            return NSWorkspace.shared.icon(forFile: url.path)
        }()
        return Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }

    @ViewBuilder
    func formulaIcon(for pkg: HomebrewPackageItem, size: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let iconURL = pkg.linkedAppURL {
                appIcon(for: iconURL, size: size)
            } else {
                let spec = Self.formulaSymbolSpec(for: pkg.name)
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(spec.tint.opacity(0.16))
                        .overlay(
                            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                                .strokeBorder(spec.tint.opacity(0.35), lineWidth: 0.8)
                        )
                    Image(systemName: spec.symbol)
                        .font(.system(size: size * 0.44, weight: .semibold))
                        .foregroundStyle(spec.tint)
                }
                .frame(width: size, height: size)
            }

            HomebrewMugIcon(size: max(12, size * 0.40))
                .offset(x: 3, y: 3)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    func dependencyIcon(for dep: HomebrewDependencyLink, size: CGFloat) -> some View {
        if let installed = service.homebrewPackages.first(where: { $0.name == dep.name }),
           let iconURL = installed.linkedAppURL {
            appIcon(for: iconURL, size: size)
        } else {
            let spec = Self.formulaSymbolSpec(for: dep.name)
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(spec.tint.opacity(0.13))
                Image(systemName: spec.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(spec.tint)
            }
            .frame(width: size, height: size)
        }
    }

    private static func formulaSymbolSpec(for name: String) -> (symbol: String, tint: Color) {
        let lower = name.lowercased()
        if lower.contains("aws") || lower.contains("gcloud") || lower.contains("azure") {
            return ("cloud.fill", UI.caffeinateAccent)
        } else if lower.contains("gh") || lower.contains("glab") || lower.contains("git") {
            return ("point.3.connected.trianglepath.dotted", UI.writingAccent)
        } else if lower.contains("python") || lower.contains("pyenv") || lower.contains("node") || lower.contains("go") || lower.contains("rust") || lower.contains("ruby") {
            return ("chevron.left.forwardslash.chevron.right", UI.statsAccent)
        } else if lower.contains("tmux") || lower.contains("zsh") || lower.contains("bash") || lower.contains("fish") || lower.contains("vim") || lower.contains("nvim") {
            return ("rectangle.split.2x1.fill", UI.lokiGreen)
        } else if lower.contains("rsvg") || lower.contains("cairo") || lower.contains("jpeg") || lower.contains("png") || lower.contains("tiff") || lower.contains("webp") || lower.contains("harfbuzz") || lower.contains("pango") || lower.contains("freetype") {
            return ("photo.stack.fill", UI.cleanerAccent)
        } else if lower.contains("ssl") || lower.contains("cert") || lower.contains("gpg") || lower.contains("ssh") || lower.contains("krb") {
            return ("lock.shield.fill", UI.lokiGreen)
        } else if lower.contains("sql") || lower.contains("db") || lower.contains("redis") || lower.contains("postgres") {
            return ("cylinder.split.1x2.fill", UI.windowsAccent)
        } else {
            return ("shippingbox.fill", UI.cleanerAccent)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.pathExtension == "app" {
                    Task { @MainActor in
                        service.inspectApp(at: url)
                    }
                }
            }
        }
        return true
    }
}
