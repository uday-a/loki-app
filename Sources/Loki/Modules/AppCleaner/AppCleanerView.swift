import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Subtab modes for App Manager.
public enum AppManagerTab: String, CaseIterable, Identifiable {
    case installed = "Installed Applications"
    case homebrew = "Homebrew and Casks"
    case leftovers = "Leftover Debris"
    public var id: String { rawValue }
}

/// Filter for application fleet roster.
public enum AppFleetFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case running = "Running"
    case homebrew = "Homebrew"
    case silicon = "Apple Silicon"
    case universal = "Universal"
    case intel = "Intel"
    case hasCaches = "Caches"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .running: return "bolt.horizontal.fill"
        case .homebrew: return "shippingbox.fill"
        case .silicon: return "cpu"
        case .universal: return "square.stack.3d.down.right"
        case .intel: return "gearshape.2"
        case .hasCaches: return "sparkles"
        }
    }
}

/// Category filter for storage breakdown locations.
public enum StorageCategoryFilter: String, CaseIterable, Identifiable {
    case executable = "App executable"
    case userData = "User data"
    case caches = "Caches and WebKit"
    case config = "Config and logs"

    public var id: String { rawValue }

    public func matches(_ category: ResidualCategory) -> Bool {
        switch self {
        case .executable:
            return category == .application
        case .userData:
            return category == .applicationSupport || category == .containers || category == .groupContainers
        case .caches:
            return category == .caches || category == .webKit
        case .config:
            return category == .preferences || category == .logs || category == .savedState || category == .launchAgents
        }
    }
}

/// Backwards compatibility alias
public typealias AppArchFilter = AppFleetFilter

/// Filter pill options for the Homebrew Formulae view.
public enum HomebrewFormulaFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All Formulae"
    case withDeps = "With Dependencies"
    case standalone = "Standalone"

    public var id: String { rawValue }
}

/// Filter pill options inside an expanded formula's dependency drawer.
public enum HomebrewDrawerFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case direct = "Direct"
    case transitive = "Transitive"
    case unique = "Unique"

    public var id: String { rawValue }
}

/// Native App Manager page: application inventory, architecture insights,
/// storage breakdown, safe cache purging, and residual debris cleaner.
public struct AppCleanerView: View {
    @Bindable private var service = AppCleanerService.shared
    @State private var activeTab: AppManagerTab = .installed
    @State private var fleetFilter: AppFleetFilter = .all
    @State private var sortOrder: AppSortOrder = .size
    @State private var selectedStorageCategory: StorageCategoryFilter? = nil
    @State private var isDropTargeted: Bool = false
    @State private var isConfirmingCleanAllLeftovers: Bool = false
    @State private var pendingLeftoverSnapshots: [ScannedApp] = []
    @State private var pendingMaintenanceSnapshot: ScannedApp? = nil
    @State private var isConfirmingPurgeCaches: Bool = false
    @State private var isConfirmingResetApp: Bool = false
    @State private var preparingUninstallAppId: String? = nil
    @State private var isConfirmingUninstall: Bool = false
    @State private var isConfirmingForceQuit: Bool = false
    @State private var expandedFormulaIds: Set<String> = []
    @State private var formulaKindFilter: HomebrewFormulaFilter = .all
    @State private var drawerFilterByFormula: [String: HomebrewDrawerFilter] = [:]
    @State private var copiedCommand: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "App Manager",
            subtitle: "Manage applications, storage, and leftover files.",
            tint: UI.cleanerAccent,
            isFullWidth: true,
            scrollable: false,
            trailing: {
                HStack(spacing: UI.spaceMD) {
                    let scanning = service.isScanning || service.isScanningHomebrew
                    Button {
                        withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                            service.refreshApps()
                            service.refreshHomebrewPackages(force: true)
                        }
                    } label: {
                        Label {
                            Text(scanning ? "Scanning…" : "Scan again")
                        } icon: {
                            if scanning {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                    .buttonStyle(PanelButtonStyle())
                    .disabled(scanning)
                    .actionTooltip(scanning ? "Reading installed apps…" : "Rescan installed applications, Homebrew formulae, and leftover debris")
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if service.isTrashing, let progress = service.trashingProgress {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Moving items to Trash… (\(progress.current) of \(progress.total))")
                                .font(UI.cardTitleFont)
                                .foregroundStyle(UI.textPrimary)
                            Text(progress.currentAppName)
                                .font(UI.captionFont)
                                .foregroundStyle(UI.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .fill(UI.surfaceRaised)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .strokeBorder(UI.cleanerAccent.opacity(0.4), lineWidth: 1)
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let errorMsg = service.trashErrorMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(UI.cleanerAccent)
                        Text(errorMsg)
                            .font(UI.bodyFont)
                            .foregroundStyle(UI.textPrimary)
                        Spacer()
                        if service.needsAppManagementPermission {
                            Button {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
                                    NSWorkspace.shared.open(url)
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "lock.open.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("Allow in System Settings…")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .foregroundStyle(UI.cleanerAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule()
                                        .fill(UI.cleanerAccent.opacity(0.14))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(UI.cleanerAccent.opacity(0.35), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .actionTooltip("Open Privacy & Security · App Management to allow Loki to uninstall apps")
                        }
                        Button {
                            service.trashErrorMessage = nil
                            service.needsAppManagementPermission = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(UI.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .actionTooltip("Dismiss notice")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .fill(UI.cleanerAccent.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .strokeBorder(UI.cleanerAccent.opacity(0.35), lineWidth: 1)
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let feedback = service.trashedFeedbackMessage {
                    AutoDismissBanner(
                        id: "cleaner.trashed.feedback",
                        icon: "checkmark.circle.fill",
                        tint: UI.lokiGreen,
                        message: feedback
                    ) {
                        withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                            service.trashedFeedbackMessage = nil
                        }
                    }
                }

                if service.isRunningBrewAction, let brewStatus = service.activeBrewActionText {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text(brewStatus)
                            .font(UI.cardTitleFont)
                            .foregroundStyle(UI.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .fill(UI.surfaceRaised)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                            .strokeBorder(UI.cleanerAccent.opacity(0.4), lineWidth: 1)
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                switch activeTab {
                case .installed:
                    // Native macOS Master-Detail Split Layout
                    GeometryReader { geometry in
                        HStack(alignment: .top, spacing: UI.spaceLG) {
                            appListColumn
                                .frame(width: geometry.size.width < 900 ? 200 : 270)
                                .frame(maxHeight: .infinity)

                            Divider()

                            ScrollView {
                                VStack(alignment: .leading, spacing: UI.spaceLG) {
                                    // Same list the roster shows (filter, search, sort), so the
                                    // detail pane never offers Uninstall for an app that isn't listed.
                                    let listed = displayedApps
                                    if let selected = listed.first(where: { $0.id == service.selectedAppId }) ?? listed.first {
                                        appDetailHub(for: selected)
                                    } else {
                                        emptySelectionCard
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .padding(.bottom, UI.spaceXL)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .homebrew:
                    ScrollView {
                        homebrewFormulaeView
                            .padding(.bottom, UI.spaceXL)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .leftovers:
                    // Dedicated Leftover Debris View
                    ScrollView {
                        leftoversView
                            .padding(.bottom, UI.spaceXL)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .pageNavigation(selection: activeTab.rawValue) {
            PageTabs(label: "App Manager views", items: AppManagerTab.allCases,
                     selection: $activeTab, title: tabTitle)
        }
        .confirmationDialog(
            "Clean all leftovers?",
            isPresented: $isConfirmingCleanAllLeftovers,
            titleVisibility: .visible
        ) {
            Button("Move all leftovers to Trash", role: .destructive) {
                let confirmed = pendingLeftoverSnapshots
                Task {
                    try? await service.cleanAllOrphanedLeftovers(expectedApps: confirmed)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Move all \(pendingLeftoverSnapshots.count) leftover clusters (\(AppCleanerProtection.formatBytes(pendingLeftoverSnapshots.reduce(0) { $0 + $1.totalBytes }))) from deleted applications to macOS Trash? This action is 100% reversible via Finder's Trash.")
        }
        .onAppear {
            service.prepareForDisplay()
            if activeTab == .homebrew { service.refreshHomebrewPackages() }
        }
        .onDisappear { service.stopWatchingHomebrewDirectories() }
        .onChange(of: activeTab) { _, newTab in
            if newTab == .homebrew {
                service.refreshHomebrewPackages()
            } else {
                service.refreshAppsIfStale()
            }
        }
    }

    // MARK: - Mode Switcher Bar (Installed · Homebrew · Leftovers)

    private func tabTitle(_ tab: AppManagerTab) -> String {
        switch tab {
        case .installed: "Installed (\(service.installedAppsCount))"
        case .homebrew: "Homebrew (\(service.homebrewFormulaeCount))"
        case .leftovers: "Leftovers (\(service.orphanedAppsCount))"
        }
    }

    // MARK: - Left Column: Application Fleet

    private var appListColumn: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            SearchFieldWell("Search applications…", text: $service.searchQuery,
                            clearID: "app-cleaner-clear-installed", surface: .inset)

            // Fleet Filter & Sort Controls
            HStack(spacing: 8) {
                LokiDropdownPill(fleetFilter.rawValue) {
                    ForEach(AppFleetFilter.allCases) { filter in
                        Button {
                            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                                fleetFilter = filter
                            }
                        } label: {
                            Label(filter.rawValue, systemImage: filter.symbolName)
                        }
                    }
                }
                .fixedSize()
                .actionTooltip("Filter application fleet")

                Spacer()

                LokiDropdownPill(sortOrder.rawValue) {
                    ForEach(AppSortOrder.allCases) { sort in
                        Button {
                            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                                sortOrder = sort
                            }
                        } label: {
                            Label(sort.rawValue, systemImage: sort.symbolName)
                        }
                    }
                }
                .fixedSize()
                .actionTooltip("Sort applications by \(sortOrder.rawValue)")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)

            // Architecture Fleet Breakdown (Round 14)
            let baseApps = service.apps.filter { !$0.isOrphaned }
            if !baseApps.isEmpty {
                let siliconCount = baseApps.filter { $0.architecture == .appleSilicon }.count
                let universalCount = baseApps.filter { $0.architecture == .universal }.count
                let intelCount = baseApps.filter { $0.architecture == .intel }.count

                let archSegments: [SegmentedDistributionBar.Segment] = [
                    .init(id: "silicon", value: Double(siliconCount), color: UI.statsAccent, label: "Apple Silicon"),
                    .init(id: "universal", value: Double(universalCount), color: UI.writingAccent, label: "Universal"),
                    .init(id: "intel", value: Double(intelCount), color: UI.caffeinateAccent, label: "Intel")
                ]

                VStack(alignment: .leading, spacing: 3) {
                    SegmentedDistributionBar(segments: archSegments, height: 4)

                    HStack(spacing: 8) {
                        HStack(spacing: 3) {
                            Circle().fill(UI.statsAccent).frame(width: 5, height: 5)
                            Text("\(siliconCount) Silicon")
                                .font(UI.captionFont.monospacedDigit())
                                .foregroundStyle(UI.textSecondary)
                        }
                        HStack(spacing: 3) {
                            Circle().fill(UI.writingAccent).frame(width: 5, height: 5)
                            Text("\(universalCount) Universal")
                                .font(UI.captionFont.monospacedDigit())
                                .foregroundStyle(UI.textSecondary)
                        }
                        if intelCount > 0 {
                            HStack(spacing: 3) {
                                Circle().fill(UI.caffeinateAccent).frame(width: 5, height: 5)
                                Text("\(intelCount) Intel")
                                    .font(UI.captionFont.monospacedDigit())
                                    .foregroundStyle(UI.textSecondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
            }

            let list = displayedApps
            Text("\(list.count) \(list.count == 1 ? "application" : "applications")")
                .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                .padding(.horizontal, 4)

            // App List Roster (No Checkboxes!)
            VStack(spacing: 2) {
                if list.isEmpty {
                    VStack(spacing: 10) {
                        if service.isScanning {
                            LoadingRow("Reading installed apps…")
                        } else if !service.searchQuery.isEmpty {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 22))
                                .foregroundStyle(UI.textTertiary)
                            VStack(spacing: 3) {
                                Text("No applications found")
                                    .font(UI.cardTitleFont)
                                    .foregroundStyle(UI.textPrimary)
                                Text("No apps matched \"\(service.searchQuery)\"")
                                    .font(UI.captionFont)
                                    .foregroundStyle(UI.textTertiary)
                                    .multilineTextAlignment(.center)
                            }
                            Button("Clear search") {
                                withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                                    service.searchQuery = ""
                                }
                            }
                            .buttonStyle(PanelButtonStyle())
                            .actionTooltip("Clear the search and show all applications")
                            .padding(.top, 4)
                        } else {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(.system(size: 22))
                                .foregroundStyle(UI.textTertiary)
                            VStack(spacing: 3) {
                                Text("No matching applications")
                                    .font(UI.cardTitleFont)
                                    .foregroundStyle(UI.textPrimary)
                                Text("None of your applications match '\(fleetFilter.rawValue)'.")
                                    .font(UI.captionFont)
                                    .foregroundStyle(UI.textTertiary)
                            }
                            Button("Reset filter") {
                                withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                                    fleetFilter = .all
                                }
                            }
                            .buttonStyle(PanelButtonStyle())
                            .actionTooltip("Show all applications")
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 40)
                    .padding(.horizontal, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(list) { app in
                                appRosterRow(app)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(4)
            .tileSurface()
            if service.homebrewFormulaeCount > 0 {
                Button { activeTab = .homebrew } label: {
                    HStack(spacing: 6) {
                        HomebrewMugIcon(size: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Homebrew · \(service.homebrewFormulaeCount)").font(UI.captionFont)
                            Text("\(service.homebrewDependenciesCount) deps · \(AppCleanerProtection.formatBytes(service.homebrewTotalBytes))")
                                .font(.system(size: 10).monospacedDigit()).foregroundStyle(UI.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .actionTooltip("Open Homebrew formulae and dependencies")
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var displayedApps: [ScannedApp] {
        let base = service.apps.filter { !$0.isOrphaned }
        let fleetFiltered: [ScannedApp]
        switch fleetFilter {
        case .all: fleetFiltered = base
        case .running: fleetFiltered = base.filter { $0.isRunning }
        case .homebrew: fleetFiltered = base.filter { $0.provenance == .homebrew }
        case .silicon: fleetFiltered = base.filter { $0.architecture == .appleSilicon }
        case .universal: fleetFiltered = base.filter { $0.architecture == .universal }
        case .intel: fleetFiltered = base.filter { $0.architecture == .intel }
        case .hasCaches: fleetFiltered = base.filter { $0.hasCaches }
        }

        let q = service.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty ? fleetFiltered : fleetFiltered.filter { app in
            app.name.lowercased().contains(q) || app.id.lowercased().contains(q)
        }

        switch sortOrder {
        case .size:
            return filtered.sorted { $0.totalBytes > $1.totalBytes }
        case .name:
            return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .architecture:
            return filtered.sorted {
                if $0.architecture.rank != $1.architecture.rank {
                    return $0.architecture.rank < $1.architecture.rank
                }
                return $0.totalBytes > $1.totalBytes
            }
        case .recent:
            return filtered.sorted {
                ($0.lastModifiedDate ?? .distantPast) > ($1.lastModifiedDate ?? .distantPast)
            }
        }
    }

    private func appRosterRow(_ app: ScannedApp) -> some View {
        let isSelected = (service.selectedAppId == app.id)

        return Button {
            service.selectedAppId = app.id
        } label: {
            HStack(spacing: 9) {
                if let url = app.bundleURL {
                    appIcon(for: url, size: 24)
                } else {
                    Image(systemName: "app.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(UI.textTertiary)
                        .frame(width: 24, height: 24)
                }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(UI.textPrimary)
                            .lineLimit(1)

                        if app.provenance == .homebrew {
                            HomebrewMugIcon(size: 12)
                        }

                        if app.isRunning {
                            Circle()
                                .fill(UI.lokiGreen)
                                .frame(width: 5, height: 5)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(sortOrder == .recent ? app.lastModifiedFormatted : "v\(app.version) · \(app.architecture.rawValue)")
                            .font(UI.captionFont)
                            .foregroundStyle(UI.textTertiary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(AppCleanerProtection.formatBytes(app.totalBytes))
                            .font(UI.captionFont.monospacedDigit())
                            .foregroundStyle(isSelected ? UI.textPrimary : UI.textSecondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .actionTooltip("\(app.name) · \(app.architecture.rawValue) · \(AppCleanerProtection.formatBytes(app.totalBytes))")
        .interactiveRowHover(horizontalInset: 2, verticalInset: 1)
        .background(
            RoundedRectangle(cornerRadius: UI.controlRadius, style: .continuous)
                .fill(isSelected ? UI.navSelectedFill : Color.clear)
        )
    }

    // MARK: - Right Column: App Detail & Management Hub

    private func appDetailHub(for app: ScannedApp) -> some View {
        VStack(alignment: .leading, spacing: UI.sectionSpacing) {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                appIdentity(for: app)
                PanelDivider()
                appFootprint(for: app)
                storageCompositionSection(for: app)
                appProcessActions(for: app)
            }
            .moduleLead()

            storageLocationsSection(for: app)
            ModuleDisclosure("Runtime and startup", symbol: "waveform.path.ecg",
                             summary: runtimeSummary(for: app)) {
                processDiagnosticsSection(for: app)
            }
            ModuleSection("Maintenance", symbol: "wrench.and.screwdriver") { appMaintenanceActions(for: app) }
        }
    }

    private func runtimeSummary(for app: ScannedApp) -> String {
        if let telemetry = service.liveProcessTelemetry(for: app) {
            return "\(AppCleanerProtection.formatBytes(Int64(telemetry.ramBytes))) · \(String(format: "%.1f%%", telemetry.cpuPercent))"
        }
        return app.hasLaunchAgent ? "Launch agent" : "On demand"
    }

    private func appIdentity(for app: ScannedApp) -> some View {
        HStack(spacing: 14) {
            if let bundleURL = app.bundleURL {
                appIcon(for: bundleURL, size: 52)
            } else {
                Image(systemName: "app.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(UI.statsAccent)
                    .frame(width: 52, height: 52)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(UI.pageTitleFont)
                    .foregroundStyle(UI.textPrimary)
                    .lineLimit(2)
                Text("v\(app.version) · \(app.architecture.rawValue) · \(app.provenance.rawValue)")
                    .font(UI.captionFont.monospacedDigit())
                    .foregroundStyle(UI.textSecondary)
                    .lineLimit(1)
                Text(app.id)
                    .font(UI.monoFont)
                    .foregroundStyle(UI.textTertiary)
                    .lineLimit(1)
                    .help(app.id)
                if app.isRunning {
                    HStack(spacing: 5) {
                        Circle().fill(UI.lokiGreen).frame(width: 5, height: 5)
                        Text(app.runningPID.map { "Running · PID \($0)" } ?? "Running")
                            .font(UI.captionFont.monospacedDigit())
                            .foregroundStyle(UI.lokiGreen)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func appFootprint(for app: ScannedApp) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AppCleanerProtection.formatBytes(app.totalBytes))
                .font(UI.leadFont.monospacedDigit())
                .foregroundStyle(UI.textPrimary)
            Text("\(app.residuals.count) \(app.residuals.count == 1 ? "location" : "locations") · \(app.cachesBytes == 0 ? "No cached data" : AppCleanerProtection.formatBytes(app.cachesBytes) + " cached")")
                .font(UI.captionFont.monospacedDigit())
                .foregroundStyle(UI.textSecondary)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // Full labels when the detail column has room; icon-only (tooltips name each action)
    // when the window is narrow, so the row never pushes the card past the window edge.
    // Dialogs sit on the wrapper, not the rows: ViewThatFits keeps both rows in the tree.
    private func appProcessActions(for app: ScannedApp) -> some View {
        ViewThatFits(in: .horizontal) {
            processButtonRow(for: app)
            processButtonRow(for: app).labelStyle(.iconOnly)
        }
        .confirmationDialog(
            "Force quit \(app.name)?",
            isPresented: $isConfirmingForceQuit,
            titleVisibility: .visible
        ) {
            Button("Force quit", role: .destructive) {
                service.terminateApp(for: app.id, force: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Are you sure you want to force quit \(app.name)? Any unsaved work or document changes will be lost.")
        }
    }

    private func processButtonRow(for app: ScannedApp) -> some View {
        HStack(spacing: 6) {
            Button {
                service.openApp(app)
            } label: {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(PanelButtonStyle(isPrimary: true))
            .actionTooltip("Open \(app.name)")
            .fixedSize()

            Button {
                service.revealInFinder(app)
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
            .buttonStyle(PanelButtonStyle())
            .actionTooltip("Show \(app.name) in Finder")
            .fixedSize()

            if app.isRunning {
                Button {
                    service.terminateApp(for: app.id, force: false)
                } label: {
                    Label("Quit", systemImage: "power")
                }
                .buttonStyle(PanelButtonStyle())
                .actionTooltip("Gracefully request \(app.name) to quit")
                .fixedSize()

                Button {
                    isConfirmingForceQuit = true
                } label: {
                    Label("Force quit", systemImage: "bolt.slash")
                }
                .buttonStyle(PanelButtonStyle(isDestructive: true))
                .actionTooltip("Immediately terminate \(app.name)")
                .fixedSize()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func appMaintenanceActions(for app: ScannedApp) -> some View {
        let confirmedApp = pendingMaintenanceSnapshot ?? app
        return ViewThatFits(in: .horizontal) {
            maintenanceButtonRow(for: app)
            maintenanceButtonRow(for: app).labelStyle(.iconOnly)
        }
        .confirmationDialog(
            "Purge caches for \(confirmedApp.name)?",
            isPresented: $isConfirmingPurgeCaches,
            titleVisibility: .visible
        ) {
            Button("Purge caches (\(AppCleanerProtection.formatBytes(confirmedApp.cachesBytes)))", role: .destructive) {
                guard let confirmed = pendingMaintenanceSnapshot else { return }
                pendingMaintenanceSnapshot = nil
                Task {
                    try? await service.purgeCaches(for: confirmed.id, expectedApp: confirmed)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clean \(AppCleanerProtection.formatBytes(confirmedApp.cachesBytes)) of temporary cache files for \(confirmedApp.name)? Your user data, databases, and login credentials will remain intact.")
        }
        .alert(
            "Reset state for \(confirmedApp.name)?",
            isPresented: $isConfirmingResetApp
        ) {
            Button("Reset application state", role: .destructive) {
                guard let confirmed = pendingMaintenanceSnapshot else { return }
                pendingMaintenanceSnapshot = nil
                Task {
                    try? await service.resetAppState(for: confirmed.id, expectedApp: confirmed)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Move \(confirmedApp.name)'s preferences, caches, and saved state (\(AppCleanerProtection.formatBytes(confirmedApp.resetStateBytes))) to Trash? The app and its data folders will be kept.")
        }
        .alert(
            "Uninstall \(confirmedApp.name)?",
            isPresented: $isConfirmingUninstall
        ) {
            Button("Move to Trash (\(AppCleanerProtection.formatBytes(confirmedApp.totalBytes)))", role: .destructive) {
                guard let confirmed = pendingMaintenanceSnapshot else { return }
                pendingMaintenanceSnapshot = nil
                Task {
                    try? await service.uninstallApp(for: confirmed.id, expectedApp: confirmed)
                }
            }
            .disabled(service.isTrashing)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Move \(confirmedApp.name) \(confirmedApp.version) and its data to macOS Trash? You can restore the app at any time from Finder's Trash.")
        }
    }

    private func maintenanceButtonRow(for app: ScannedApp) -> some View {
        HStack(spacing: 6) {
            Button {
                pendingMaintenanceSnapshot = app
                isConfirmingPurgeCaches = true
            } label: {
                Label(
                    app.hasCaches ? "Purge cache (\(AppCleanerProtection.formatBytes(app.cachesBytes)))" : "Cache clean",
                    systemImage: app.hasCaches ? "sparkles" : "checkmark"
                )
            }
            .buttonStyle(PanelButtonStyle())
            .disabled(!app.hasCaches || service.isTrashing)
            .actionTooltip(app.hasCaches ? "Safely remove temporary WebKit & network caches" : "No temporary caches to purge", enabled: app.hasCaches && !service.isTrashing)
            .fixedSize()

            Button {
                pendingMaintenanceSnapshot = app
                isConfirmingResetApp = true
            } label: {
                Label("Reset…", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(PanelButtonStyle())
            .disabled(service.isTrashing)
            .actionTooltip("Move preferences and cached state to Trash while keeping the app binary")
            .fixedSize()

            Button {
                preparingUninstallAppId = app.id
                Task {
                    defer { preparingUninstallAppId = nil }
                    guard let prepared = await service.prepareUninstall(for: app), service.selectedAppId == app.id else { return }
                    pendingMaintenanceSnapshot = prepared
                    isConfirmingUninstall = true
                }
            } label: {
                if preparingUninstallAppId == app.id {
                    Label("Preparing…", systemImage: "trash")
                } else {
                    Label(app.isRunning ? "Quit and uninstall…" : "Uninstall…", systemImage: "trash")
                }
            }
            .buttonStyle(PanelButtonStyle(isDestructive: true))
            .disabled(service.isTrashing || preparingUninstallAppId != nil)
            .actionTooltip("Quit \(app.name), then review what will move to Trash")
            .fixedSize()
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Process & System Diagnostics

    private func processDiagnosticsSection(for app: ScannedApp) -> some View {
        let telemetry = service.liveProcessTelemetry(for: app)

        return AdaptiveCardGrid(minimumColumnWidth: 120, maximumColumns: 2, spacing: UI.spaceMD) {
            metricItem(label: "Resident memory", value: telemetry.map { AppCleanerProtection.formatBytes(Int64($0.ramBytes)) }
                       ?? (app.isRunning ? "Unavailable" : "Not running"))
            metricItem(label: "CPU use", value: telemetry.map { String(format: "%.1f%%", $0.cpuPercent) }
                       ?? (app.isRunning ? "Unavailable" : "Not running"))
            metricItem(label: "Startup", value: app.hasLaunchAgent ? "Launch agent" : "On demand")
            metricItem(label: "Last modified", value: app.lastModifiedFormatted)
        }
    }

    private func metricItem(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(UI.captionFont).foregroundStyle(UI.textSecondary)
            Text(value).font(UI.bodyMediumFont.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Storage Composition Section

    private func storageCompositionSection(for app: ScannedApp) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let segments: [SegmentedDistributionBar.Segment] = [
                .init(id: "binary", value: Double(app.appBinaryBytes), color: UI.writingAccent, label: "App binary"),
                .init(id: "data", value: Double(app.userSupportBytes), color: UI.caffeinateAccent, label: "User data"),
                .init(id: "caches", value: Double(app.cachesBytes), color: UI.cleanerAccent, label: "Caches & WebKit"),
                .init(id: "config", value: Double(app.preferencesAndLogsBytes), color: UI.windowsAccent, label: "Config & logs")
            ]

            SegmentedDistributionBar(segments: segments.filter { $0.value > 0 }, height: 12)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 2) {
                storageLegendItem(category: .executable, name: "App", size: app.appBinaryBytes, color: UI.writingAccent)
                storageLegendItem(category: .userData, name: "Data", size: app.userSupportBytes, color: UI.caffeinateAccent)
                storageLegendItem(category: .caches, name: "Caches", size: app.cachesBytes, color: UI.cleanerAccent)
                storageLegendItem(category: .config, name: "Logs & plists", size: app.preferencesAndLogsBytes, color: UI.windowsAccent)
            }
        }
    }

    private func storageLegendItem(
        category: StorageCategoryFilter,
        name: String,
        size: Int64,
        color: Color
    ) -> some View {
        let isSelected = (selectedStorageCategory == category)
        return Button {
            withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                selectedStorageCategory = (selectedStorageCategory == category) ? nil : category
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? UI.textPrimary : UI.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(AppCleanerProtection.formatBytes(size))
                    .font(UI.captionFont.monospacedDigit())
                    .foregroundStyle(UI.textTertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isSelected ? UI.navSelectedFill : Color.clear)
            )
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .actionTooltip(isSelected ? "Show all storage locations" : "Show only \(name) locations")
    }

    // MARK: - Storage Locations on Disk

    private func storageLocationsSection(for app: ScannedApp) -> some View {
        let locations = app.residuals.filter { item in
            selectedStorageCategory?.matches(item.category) ?? true
        }.sorted { lhs, rhs in
            lhs.bytes == rhs.bytes ? lhs.url.path < rhs.url.path : lhs.bytes > rhs.bytes
        }
        let total = locations.reduce(Int64(0)) { $0 + $1.bytes }
        return ModuleSection("Locations on disk", symbol: "folder") {
            HStack {
                Text("\(locations.count) \(locations.count == 1 ? "location" : "locations") · \(AppCleanerProtection.formatBytes(total))")
                    .font(UI.captionFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                Spacer()
                if let category = selectedStorageCategory {
                    Button {
                        selectedStorageCategory = nil
                    } label: {
                        Label(category.rawValue, systemImage: "xmark.circle")
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Show all storage locations")
                    .accessibilityLabel("Clear \(category.rawValue) filter")
                }
            }
            if locations.isEmpty {
                Text("No locations in this category").font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
            }
            ForEach(locations) { item in
                HStack(alignment: .center, spacing: 7) {
                    Image(systemName: item.category.symbolName).frame(width: 17)
                        .foregroundStyle(UI.cleanerAccent).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(item.displayName).font(UI.bodyMediumFont).lineLimit(1)
                            Spacer(minLength: 3)
                            Text(AppCleanerProtection.formatBytes(item.bytes)).font(UI.captionFont.monospacedDigit())
                        }
                        if total > 0 && locations.count > 1 {
                            SegmentedDistributionBar(segments: [
                                .init(id: "used", value: Double(max(0, item.bytes)), color: UI.cleanerAccent, label: item.displayName),
                                .init(id: "rest", value: Double(max(0, total - item.bytes)), color: UI.cleanerAccent.opacity(0.15), label: "")
                            ], height: 4)
                            .accessibilityHidden(true)
                        }
                        Text(item.displayPath).lineLimit(1).truncationMode(.middle)
                            .font(UI.monoFont).foregroundStyle(UI.textSecondary)
                    }
                    .help(item.url.path)
                    ActionIconButton(id: "copy-\(item.id.uuidString)", symbol: "doc.on.doc", label: "Copy path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.url.path, forType: .string)
                    }
                    ActionIconButton(id: "reveal-\(item.id.uuidString)", symbol: "folder", label: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                    }
                }
                if item.id != locations.last?.id { PanelDivider(inset: 24) }
            }
        }
    }

    // MARK: - Homebrew Formulae & Expandable Dependencies Subtab

    private var homebrewFormulaeView: some View {
        let baseFormulae = service.filteredHomebrewPackages
        let displayedFormulae: [HomebrewPackageItem] = {
            switch formulaKindFilter {
            case .all: return baseFormulae
            case .withDeps: return baseFormulae.filter { !$0.dependencies.isEmpty }
            case .standalone: return baseFormulae.filter { $0.dependencies.isEmpty }
            }
        }()

        let expandableIds = Set(baseFormulae.filter { !$0.dependencies.isEmpty }.map(\.id))
        let allExpanded = !expandableIds.isEmpty && expandableIds.isSubset(of: expandedFormulaIds)
        let primarySelfBytes = service.primaryHomebrewPackages.reduce(Int64(0)) { $0 + $1.bytes }
        let sharedAndTransitiveBytes = max(0, service.homebrewTotalBytes - primarySelfBytes)
        let withDepsCount = service.primaryHomebrewPackages.filter { !$0.dependencies.isEmpty }.count
        let standaloneCount = service.primaryHomebrewPackages.filter { $0.dependencies.isEmpty }.count

        return VStack(alignment: .leading, spacing: UI.spaceMD) {
            // 1. Homebrew Cellar Overview & Storage Breakdown Card (Liquid-Glass Surface)
            SectionCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        HomebrewMugIcon(size: 38)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Homebrew cellar").font(UI.cardTitleFont)
                            Text("\(service.homebrewFormulaeCount) formulae · \(service.homebrewDependenciesCount) dependencies")
                                .font(UI.secondaryFont).foregroundStyle(UI.textSecondary)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(AppCleanerProtection.formatBytes(service.homebrewTotalBytes))
                                .font(UI.leadFont.monospacedDigit())
                                .redacted(reason: service.isScanningHomebrew && service.homebrewTotalBytes == 0 ? .placeholder : [])
                            Text("Cellar footprint").font(UI.captionFont).foregroundStyle(UI.textSecondary)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Button {
                                service.upgradeAllHomebrewPackages()
                            } label: {
                                Label("Upgrade all", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(PanelButtonStyle(isPrimary: true))
                            .disabled(service.isRunningBrewAction || service.primaryHomebrewPackages.isEmpty)
                            .actionTooltip("Run 'brew upgrade' across all installed formulae", enabled: !service.isRunningBrewAction)

                            if service.homebrewOrphanedDepsCount > 0 {
                                Button {
                                    service.autoremoveUnusedDependencies()
                                } label: {
                                    Label("Autoremove (\(service.homebrewOrphanedDepsCount))", systemImage: "wand.and.stars")
                                }
                                .buttonStyle(PanelButtonStyle())
                                .disabled(service.isRunningBrewAction)
                                .actionTooltip("Run 'brew autoremove' to remove unused dependencies", enabled: !service.isRunningBrewAction)
                            }

                            Button {
                                service.cleanupHomebrewCache()
                            } label: {
                                Label(
                                    service.homebrewCacheBytes > 0
                                        ? "Clean up cache (\(AppCleanerProtection.formatBytes(service.homebrewCacheBytes)))"
                                        : "Clean up cache",
                                    systemImage: "sparkles"
                                )
                            }
                            .buttonStyle(PanelButtonStyle())
                            .disabled(service.isRunningBrewAction)
                            .actionTooltip("Run 'brew cleanup' to remove old versions and cached downloads", enabled: !service.isRunningBrewAction)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    // Row 2: Proportional Cellar Storage Bar (Primary Formulae vs Dependencies vs Cache)
                    if service.homebrewTotalBytes > 0 {
                        let segments: [SegmentedDistributionBar.Segment] = [
                            .init(id: "primary", value: Double(max(1, primarySelfBytes)), color: UI.cleanerAccent, label: "Primary formulae"),
                            .init(id: "deps", value: Double(sharedAndTransitiveBytes), color: UI.writingAccent, label: "Installed dependencies"),
                            .init(id: "cache", value: Double(service.homebrewCacheBytes), color: UI.statsAccent, label: "Download cache")
                        ].filter { $0.value > 0 }

                        VStack(alignment: .leading, spacing: 6) {
                            SegmentedDistributionBar(segments: segments, height: 6)

                            HStack(spacing: 18) {
                                HStack(spacing: 5) {
                                    Circle().fill(UI.cleanerAccent).frame(width: 6, height: 6)
                                    Text("Primary formulae (\(service.homebrewFormulaeCount)): \(AppCleanerProtection.formatBytes(primarySelfBytes))")
                                        .font(UI.captionFont.monospacedDigit())
                                        .foregroundStyle(UI.textSecondary)
                                }
                                HStack(spacing: 5) {
                                    Circle().fill(UI.writingAccent).frame(width: 6, height: 6)
                                    Text("Installed dependencies (\(service.homebrewDependenciesCount)): \(AppCleanerProtection.formatBytes(sharedAndTransitiveBytes))")
                                        .font(UI.captionFont.monospacedDigit())
                                        .foregroundStyle(UI.textSecondary)
                                }
                                if service.homebrewCacheBytes > 0 {
                                    HStack(spacing: 5) {
                                        Circle().fill(UI.statsAccent).frame(width: 6, height: 6)
                                        Text("Brew cache: \(AppCleanerProtection.formatBytes(service.homebrewCacheBytes))")
                                            .font(UI.captionFont.monospacedDigit())
                                            .foregroundStyle(UI.textSecondary)
                                    }
                                }
                            }
                        }
                    }

                    PanelDivider()

                    // Row 3: Search, Filter Tabs, Sort & Expand/Collapse Toolbar
                    VStack(alignment: .leading, spacing: 10) {
                        SearchFieldWell("Search formulae, CLI commands ($ gh, $ aws), or dependencies…",
                                        text: $service.homebrewSearchQuery,
                                        clearID: "app-cleaner-clear-homebrew", surface: .inset)
                        .frame(maxWidth: .infinity)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                // Quick Filter Segment Pills (All / With Deps / Standalone)
                                HStack(spacing: 3) {
                                    formulaFilterButton(title: "All", count: baseFormulae.count, filter: .all)
                                    formulaFilterButton(title: "With deps", count: withDepsCount, filter: .withDeps)
                                    formulaFilterButton(title: "Standalone", count: standaloneCount, filter: .standalone)
                                }
                                .padding(2.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(UI.insetFill)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(UI.controlBorder, lineWidth: 0.8)
                                        )
                                )

                                // Sort Order Menu
                                Menu {
                                    ForEach(HomebrewSortOrder.allCases) { sort in
                                        Button {
                                            withAnimation(reduceMotion ? nil : UI.Motion.settle) {
                                                service.homebrewSortOrder = sort
                                            }
                                        } label: {
                                            Label(sort.rawValue, systemImage: sort.symbolName)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: service.homebrewSortOrder.symbolName)
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("Sort: \(service.homebrewSortOrder.rawValue)")
                                            .font(.system(size: 11.5, weight: .medium))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(UI.insetFill)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .strokeBorder(UI.controlBorder, lineWidth: 1)
                                            )
                                    )
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .actionTooltip("Sort Homebrew formulae")

                                if !expandableIds.isEmpty {
                                    Button {
                                        withAnimation(reduceMotion ? nil : UI.Motion.settle) {
                                            if allExpanded {
                                                expandedFormulaIds.removeAll()
                                            } else {
                                                expandedFormulaIds.formUnion(expandableIds)
                                            }
                                        }
                                    } label: {
                                        Label(
                                            allExpanded ? "Collapse all dependencies" : "Expand all dependencies",
                                            systemImage: allExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                                        )
                                    }
                                    .buttonStyle(PanelButtonStyle())
                                    .actionTooltip(allExpanded ? "Collapse all formula dependency lists" : "Expand all formula dependency lists")
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }

            // 2. Formulae List (with expandable Dependencies hidden by default under each Formula)
            if displayedFormulae.isEmpty {
                SectionCard {
                    VStack(spacing: 12) {
                        if service.isScanningHomebrew {
                            LoadingRow("Reading Homebrew formulae…")
                        } else {
                            HomebrewMugIcon(size: 36)
                            Text(service.primaryHomebrewPackages.isEmpty ? "No Homebrew formulae found" : "No matching formulae")
                                .font(UI.cardTitleFont)
                                .foregroundStyle(UI.textPrimary)
                            Text(service.primaryHomebrewPackages.isEmpty
                                 ? "No top-level Homebrew formulae were found in /opt/homebrew/Cellar or /usr/local/Cellar."
                                 : "Try adjusting your search query or filter.")
                                .font(UI.secondaryFont)
                                .foregroundStyle(UI.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(displayedFormulae) { pkg in
                        homebrewFormulaAccordionCard(pkg)
                    }
                }
                .animation(reduceMotion ? nil : UI.Motion.settle, value: expandedFormulaIds)
            }
        }
    }

    private func formulaFilterButton(title: String, count: Int, filter: HomebrewFormulaFilter) -> some View {
        let isSelected = (formulaKindFilter == filter)
        return Button {
            withAnimation(reduceMotion ? nil : UI.Motion.settle) {
                formulaKindFilter = filter
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? UI.textPrimary : UI.textSecondary)
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isSelected ? UI.textPrimary : UI.textTertiary)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(isSelected ? UI.cleanerAccent.opacity(0.25) : UI.surfaceRaised.opacity(0.5))
                    )
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? UI.navSelectedFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .actionTooltip(filter == .all ? "Show all formulae"
                       : filter == .withDeps ? "Show only formulae with dependencies"
                       : "Show only standalone formulae")
    }

    private func homebrewFormulaAccordionCard(_ pkg: HomebrewPackageItem) -> some View {
        let isExpanded = expandedFormulaIds.contains(pkg.id)
        let depCount = pkg.dependencies.count
        let drawerFilter = drawerFilterByFormula[pkg.id] ?? .all
        let headerSpacing: CGFloat = 12
        let disclosureWidth: CGFloat = 22
        let formulaIconSize: CGFloat = 38

        let displayedDeps: [HomebrewDependencyLink] = {
            switch drawerFilter {
            case .all: return pkg.dependencies
            case .direct: return pkg.directDependencies
            case .transitive: return pkg.transitiveDependencies
            case .unique: return pkg.dependencies.filter(\.isUniqueToOwner)
            }
        }()

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    Button {
                        guard depCount > 0 else { return }
                        withAnimation(reduceMotion ? nil : UI.Motion.settle) {
                            if isExpanded {
                                expandedFormulaIds.remove(pkg.id)
                            } else {
                                expandedFormulaIds.insert(pkg.id)
                            }
                        }
                    } label: {
                        HStack(spacing: headerSpacing) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(depCount > 0 ? UI.insetFill : Color.clear)
                                    .frame(width: disclosureWidth, height: disclosureWidth)
                                Image(systemName: depCount == 0 ? "minus" : "chevron.right")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(depCount == 0 ? UI.textMuted : UI.textSecondary)
                                    .rotationEffect(isExpanded ? .degrees(90) : .zero)
                            }

                            formulaIcon(for: pkg, size: formulaIconSize)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(pkg.name)
                                        .font(.system(size: 14.5, weight: .bold))
                                        .foregroundStyle(UI.textPrimary)
                                        .lineLimit(2)
                                    Spacer(minLength: 8)
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(AppCleanerProtection.formatBytes(pkg.totalClosureBytes))
                                            .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                                            .foregroundStyle(UI.textPrimary)

                                        if depCount > 0 {
                                            Text("Self \(AppCleanerProtection.formatBytes(pkg.bytes)) · Deps \(AppCleanerProtection.formatBytes(pkg.dependenciesTotalBytes))")
                                                .font(.system(size: 10.5).monospacedDigit())
                                                .foregroundStyle(UI.textTertiary)
                                        } else {
                                            Text("Standalone binary")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(UI.textTertiary)
                                        }
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 7) {
                                        BadgePill("v\(pkg.version)")

                                        BadgePill(
                                            depCount == 0
                                                ? "0 dependencies"
                                                : "\(depCount) \(depCount == 1 ? "dependency" : "dependencies")",
                                            isAccent: depCount > 0
                                        )

                                        if let arch = pkg.arch {
                                            BadgePill(arch == "arm64" ? "Apple Silicon" : arch)
                                        }

                                        if let lic = pkg.license {
                                            BadgePill(lic)
                                        }
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                                if let summary = pkg.summary, !summary.isEmpty {
                                    Text(summary)
                                        .font(UI.captionFont)
                                        .foregroundStyle(UI.textSecondary)
                                        .lineLimit(1)
                                } else {
                                    Text(pkg.pathURL.path)
                                        .font(UI.captionFont)
                                        .foregroundStyle(UI.textTertiary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(depCount == 0)
                    .accessibilityLabel("\(pkg.name), \(depCount) \(depCount == 1 ? "dependency" : "dependencies")")
                    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                    .actionTooltip(isExpanded ? "Collapse \(pkg.name) dependencies" : "Expand \(pkg.name) dependencies",
                                   enabled: depCount > 0)

                    // Formula Action Controls
                    HStack(spacing: 4) {
                        if let homepage = pkg.homepage, let url = URL(string: homepage) {
                            ActionIconButton(
                                id: "brew.\(pkg.id).homepage",
                                symbol: "globe",
                                label: "Open \(pkg.name) homepage (\(homepage))"
                            ) {
                                NSWorkspace.shared.open(url)
                            }
                        }

                        ActionIconButton(
                            id: "brew.\(pkg.id).finder",
                            symbol: "folder",
                            label: "Reveal \(pkg.name) in Finder"
                        ) {
                            NSWorkspace.shared.activateFileViewerSelecting([pkg.pathURL])
                        }

                        ActionIconButton(
                            id: "brew.\(pkg.id).upgrade",
                            symbol: "arrow.triangle.2.circlepath",
                            label: "Upgrade \(pkg.name) ('brew upgrade \(pkg.name)')"
                        ) {
                            service.upgradeHomebrewPackage(pkg)
                        }
                        .disabled(service.isRunningBrewAction)

                        InlineConfirmDeleteButton(
                            id: "brew.\(pkg.id).uninstall",
                            symbol: "trash",
                            tooltip: "Uninstall \(pkg.name) via Homebrew",
                            confirmLabel: "Uninstall",
                            confirmTooltip: "Confirm running 'brew uninstall \(pkg.name)'"
                        ) {
                            service.uninstallHomebrewPackage(pkg)
                        }
                        .disabled(service.isRunningBrewAction)
                    }
                }

                if !pkg.binaries.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(pkg.binaries.prefix(3), id: \.self) { bin in
                                let isCopied = (copiedCommand == bin)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(bin, forType: .string)
                                    withAnimation(reduceMotion ? nil : UI.Motion.settle) {
                                        copiedCommand = bin
                                    }
                                    Task {
                                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                                        await MainActor.run {
                                            if copiedCommand == bin {
                                                withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                                                    copiedCommand = nil
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(isCopied ? "✓" : "$")
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        Text(bin)
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    }
                                    .foregroundStyle(isCopied ? UI.lokiGreen : UI.cleanerAccent)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(isCopied ? UI.lokiGreen.opacity(0.18) : UI.cleanerAccent.opacity(0.11))
                                    )
                                }
                                .buttonStyle(.plain)
                                .actionTooltip("Click to copy '\(bin)' to clipboard")
                            }
                            if pkg.binaries.count > 3 {
                                Text("+\(pkg.binaries.count - 3)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(UI.textTertiary)
                            }
                        }
                    }
                    .padding(.leading, disclosureWidth + formulaIconSize + 2 * headerSpacing)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .interactiveRowHover(horizontalInset: 6, verticalInset: 4)

            // Expanded Dependencies Section (hidden unless expanded)
            if isExpanded && !pkg.dependencies.isEmpty {
                PanelDivider()

                VStack(alignment: .leading, spacing: 0) {
                    // Mini Dependency Footprint Breakdown Header inside Drawer
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            let directCount = pkg.directDependencies.count
                            let transCount = pkg.transitiveDependencies.count
                            let uniqueCount = pkg.dependencies.filter(\.isUniqueToOwner).count

                            HStack(spacing: 4) {
                                Image(systemName: "point.3.connected.trianglepath.dotted")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(UI.cleanerAccent)
                                Text("Dependency map (\(pkg.dependencies.count))")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(UI.textPrimary)
                            }

                            // Drawer Sub-Filter Pills
                            HStack(spacing: 3) {
                                drawerFilterPill(pkgId: pkg.id, title: "All", count: pkg.dependencies.count, filter: .all)
                                drawerFilterPill(pkgId: pkg.id, title: "Direct", count: directCount, filter: .direct)
                                drawerFilterPill(pkgId: pkg.id, title: "Transitive", count: transCount, filter: .transitive)
                                drawerFilterPill(pkgId: pkg.id, title: "Unique", count: uniqueCount, filter: .unique)
                            }
                            .padding(2)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(UI.surfaceRaised.opacity(0.5))
                            )

                            Spacer()

                            HStack(spacing: 12) {
                                HStack(spacing: 4) {
                                    Circle().fill(UI.lokiGreen).frame(width: 5, height: 5)
                                    Text("Unique: \(AppCleanerProtection.formatBytes(pkg.uniqueDependenciesBytes))")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(UI.textSecondary)
                                }
                                HStack(spacing: 4) {
                                    Circle().fill(UI.writingAccent).frame(width: 5, height: 5)
                                    Text("Shared: \(AppCleanerProtection.formatBytes(pkg.sharedDependenciesBytes))")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(UI.textSecondary)
                                }
                            }
                        }

                        // Proportional Distribution for this Formula
                        let segs: [SegmentedDistributionBar.Segment] = [
                            .init(id: "self", value: Double(max(1, pkg.bytes)), color: UI.cleanerAccent, label: "Formula binary"),
                            .init(id: "unique", value: Double(pkg.uniqueDependenciesBytes), color: UI.lokiGreen, label: "Unique deps"),
                            .init(id: "shared", value: Double(pkg.sharedDependenciesBytes), color: UI.writingAccent, label: "Shared deps")
                        ].filter { $0.value > 0 }
                        SegmentedDistributionBar(segments: segs, height: 4)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(UI.insetFill.opacity(0.75))

                    PanelDivider()

                    ForEach(Array(displayedDeps.enumerated()), id: \.element.id) { index, dep in
                        if index > 0 {
                            PanelDivider(inset: 52)
                        }
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(dep.isDirect ? UI.writingAccent : UI.textMuted)
                                .padding(.leading, dep.isDirect ? 16 : 28)
                                .frame(width: 38, alignment: .leading)

                            dependencyIcon(for: dep, size: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(dep.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(UI.textPrimary)
                                    BadgePill("v\(dep.version)")
                                    BadgePill(dep.isDirect ? "Direct" : "Transitive", isAccent: dep.isDirect)

                                    let otherUsers = dep.sharedByPrimaryNames.filter { $0 != pkg.name }
                                    if otherUsers.isEmpty {
                                        Text("Unique to \(pkg.name)")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(UI.lokiGreen)
                                    } else {
                                        Text("Shared with \(otherUsers.joined(separator: ", "))")
                                            .font(.system(size: 10))
                                            .foregroundStyle(UI.textTertiary)
                                            .lineLimit(1)
                                    }
                                }

                                if let depSummary = dep.summary, !depSummary.isEmpty {
                                    Text(depSummary)
                                        .font(UI.captionFont)
                                        .foregroundStyle(UI.textSecondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 8)

                            Text(AppCleanerProtection.formatBytes(dep.bytes))
                                .font(UI.monoFont)
                                .foregroundStyle(UI.textSecondary)

                            if let url = dep.pathURL {
                                ActionIconButton(
                                    id: "brew.dep.\(pkg.id).\(dep.name).finder",
                                    symbol: "folder",
                                    label: "Reveal \(dep.name) in Finder"
                                ) {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7.5)
                        .interactiveRowHover(horizontalInset: 8, verticalInset: 2)
                    }
                }
                .padding(.bottom, 4)
                .background(UI.insetFill.opacity(0.40))
            }
        }
        .cardSurface()
    }

    private func drawerFilterPill(pkgId: String, title: String, count: Int, filter: HomebrewDrawerFilter) -> some View {
        let current = drawerFilterByFormula[pkgId] ?? .all
        let isSelected = (current == filter)
        return Button {
            withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                drawerFilterByFormula[pkgId] = filter
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? UI.textPrimary : UI.textSecondary)
                Text("\(count)")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isSelected ? UI.textPrimary : UI.textTertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isSelected ? UI.navSelectedFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .actionTooltip("Show \(title.lowercased()) dependencies")
    }

    // MARK: - Leftover Debris Subtab

    private var leftoversView: some View {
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
                                        .font(.system(size: 13, weight: .semibold))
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
                                        try? await service.moveToTrash(appId: orphan.id, expectedApp: orphan)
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
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
                    )
                }
            }
        }
    }

    private var emptySelectionCard: some View {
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

    private func appIcon(for url: URL, size: CGFloat) -> some View {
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
    private func formulaIcon(for pkg: HomebrewPackageItem, size: CGFloat) -> some View {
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
    private func dependencyIcon(for dep: HomebrewDependencyLink, size: CGFloat) -> some View {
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

/// Iconic Homebrew Beer Mug badge (uses `/Applications/Homebrew.app` icon when installed,
/// or renders a crisp native vector amber beer mug with foam top).
private struct HomebrewMugIcon: View {
    let size: CGFloat

    private static let cachedHomebrewAppIcon: NSImage? = {
        let path = "/Applications/Homebrew.app"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return NSWorkspace.shared.icon(forFile: path)
    }()

    var body: some View {
        if let appIcon = Self.cachedHomebrewAppIcon {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.99, green: 0.72, blue: 0.22),
                                Color(red: 0.86, green: 0.45, blue: 0.08)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "mug.fill")
                    .font(.system(size: size * 0.54, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
    }
}
