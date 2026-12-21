import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension AppCleanerView {
    // MARK: - Homebrew Formulae & Expandable Dependencies Subtab

    var homebrewFormulaeView: some View {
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
            .padding(.vertical, UI.spaceXS)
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
                                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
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
            .padding(.vertical, UI.spaceMD)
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
                                RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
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
                .padding(.bottom, UI.spaceXS)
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
}
