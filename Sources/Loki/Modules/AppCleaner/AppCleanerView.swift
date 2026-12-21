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
    @Bindable var service = AppCleanerService.shared
    @State private var activeTab: AppManagerTab = .installed
    @State private var fleetFilter: AppFleetFilter = .all
    @State private var sortOrder: AppSortOrder = .size
    @State private var selectedStorageCategory: StorageCategoryFilter? = nil
    @State private var isDropTargeted: Bool = false
    @State var isConfirmingCleanAllLeftovers: Bool = false
    @State var pendingLeftoverSnapshots: [ScannedApp] = []
    @State private var pendingMaintenanceSnapshot: ScannedApp? = nil
    @State private var isConfirmingPurgeCaches: Bool = false
    @State private var isConfirmingResetApp: Bool = false
    @State private var preparingUninstallAppId: String? = nil
    @State private var isConfirmingUninstall: Bool = false
    @State private var isConfirmingForceQuit: Bool = false
    @State var expandedFormulaIds: Set<String> = []
    @State var formulaKindFilter: HomebrewFormulaFilter = .all
    @State var drawerFilterByFormula: [String: HomebrewDrawerFilter] = [:]
    @State var copiedCommand: String? = nil
    @Environment(\.accessibilityReduceMotion) var reduceMotion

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
                    await service.cleanAllOrphanedLeftovers(expectedApps: confirmed)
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
            .padding(.horizontal, UI.spaceXS)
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
                .padding(.horizontal, UI.spaceXS)
                .padding(.vertical, 2)
            }

            let list = displayedApps
            Text("\(list.count) \(list.count == 1 ? "application" : "applications")")
                .font(UI.captionFont).foregroundStyle(UI.textSecondary)
                .padding(.horizontal, UI.spaceXS)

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
                            .padding(.top, UI.spaceXS)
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
                            .padding(.top, UI.spaceXS)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 40)
                    .padding(.horizontal, UI.spaceLG)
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
            .padding(UI.spaceXS)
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
            .padding(.horizontal, UI.spaceSM)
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
                    await service.purgeCaches(for: confirmed.id, expectedApp: confirmed)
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
                    await service.resetAppState(for: confirmed.id, expectedApp: confirmed)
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
                    await service.uninstallApp(for: confirmed.id, expectedApp: confirmed)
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

}

/// Iconic Homebrew Beer Mug badge (uses `/Applications/Homebrew.app` icon when installed,
/// or renders a crisp native vector amber beer mug with foam top).
struct HomebrewMugIcon: View {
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
