import AppKit
import SwiftUI

/// Shared category card used by the Writing Applications view and its
/// standalone legacy Applications route.
struct AppFilterCategoryCard: View {
    let category: AppCategory
    let apps: [InstalledAppInfo]
    @Bindable var appStore: AppFilterStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let enabledInGroup = apps.filter { appStore.isAppEnabled(bundleId: $0.id) }.count
        let isFiltering = !appStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isCollapsed = appStore.collapsedCategories.contains(category) && !isFiltering

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : UI.Motion.standard) {
                        appStore.toggleCategoryCollapsed(category)
                    }
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(UI.insetFill)
                            Image(systemName: category.symbolName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(UI.iconGray)
                        }
                        .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(category.title)
                                    .font(UI.cardTitleFont)
                                    .foregroundStyle(UI.textPrimary)
                                if !isFiltering {
                                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(UI.textMuted)
                                        .accessibilityHidden(true)
                                }
                            }
                            Text("\(enabledInGroup) of \(apps.count) enabled")
                                .font(UI.captionFont.monospacedDigit())
                                .foregroundStyle(UI.textSecondary)
                                .contentTransition(.numericText())
                        }
                        Spacer()
                    }
                    .padding(.trailing, UI.spaceMD)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isFiltering)
                .accessibilityLabel("\(category.title), \(enabledInGroup) of \(apps.count) enabled")
                .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
                .actionTooltip(isCollapsed ? "Expand \(category.title)" : "Collapse \(category.title)", enabled: !isFiltering)

                ModuleSwitch(
                    "Enable \(category.title)",
                    isOn: Binding(
                        get: { appStore.isGroupEnabled(apps) },
                        set: { appStore.setGroupEnabled($0, for: apps) }
                    ),
                    tooltip: "Enable or disable Writing for apps in \(category.title)"
                )
            }
            .interactiveRowHover(horizontalInset: 8, verticalInset: 2, cornerRadius: UI.controlRadius)

            if !isCollapsed {
                PanelDivider()
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                        if index > 0 { PanelDivider(inset: 40) }
                        AppFilterRowView(app: app, appStore: appStore)
                    }
                }
            }
        }
        .padding(.horizontal, UI.cardPadding)
        .padding(.vertical, UI.spaceXS)
        .cardSurface()
    }
}

/// Interactive full-width row shared by Writing's application controls.
struct AppFilterRowView: View {
    let app: InstalledAppInfo
    @Bindable var appStore: AppFilterStore

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let enabled = appStore.isAppEnabled(bundleId: app.id)
        HStack(spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                    appStore.setEnabled(!enabled, for: app.id)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(nsImage: appStore.icon(for: app))
                        .resizable()
                        .frame(width: 28, height: 28)
                        .opacity(enabled ? 1.0 : 0.45)
                        .scaleEffect(isHovered ? 1.05 : 1.0)
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: enabled)
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: isHovered)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                            .font(UI.bodyMediumFont)
                            .foregroundStyle(enabled ? UI.textPrimary : UI.textSecondary)
                            .lineLimit(1)
                            .animation(reduceMotion ? nil : UI.Motion.quick, value: enabled)
                        Text(app.id)
                            .font(UI.captionFont)
                            .foregroundStyle(isHovered ? UI.textSecondary : UI.textMuted)
                            .lineLimit(1)
                    }

                    if isHovered {
                        Rectangle()
                            .fill(enabled ? UI.lokiGreen.opacity(0.35) : UI.controlBorder.opacity(0.85))
                            .frame(maxWidth: .infinity, minHeight: 1, maxHeight: 1)
                            .padding(.horizontal, UI.spaceSM)
                            .transition(.opacity)
                        Text(enabled ? "Enabled" : "Disabled")
                            .font(UI.captionFont.monospacedDigit())
                            .foregroundStyle(enabled ? UI.lokiGreen : UI.textSecondary)
                            .transition(.opacity)
                    } else {
                        Spacer()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .actionTooltip(enabled ? "Turn off Writing in \(app.name)" : "Turn on Writing in \(app.name)")

            ModuleSwitch(
                app.name,
                isOn: Binding(
                    get: { appStore.isAppEnabled(bundleId: app.id) },
                    set: { appStore.setEnabled($0, for: app.id) }
                ),
                tooltip: "Enable or disable Writing for \(app.name)"
            )
        }
        .padding(.vertical, UI.spaceSM)
        .interactiveRowHover(horizontalInset: 8, verticalInset: 0, cornerRadius: UI.controlRadius)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                isHovered = hovering
            }
        }
    }
}
