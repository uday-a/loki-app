import AppKit
import SwiftUI

public struct ApplicationsView: View {
    @Bindable private var store = AppFilterStore.shared

    public init() {}

    public var body: some View {
        DetailPageScaffold(
            title: "Applications",
            subtitle: "All installed applications are enabled by default. Toggle an entire category or individual apps.",
            trailing: {
                HStack(spacing: UI.spaceSM) {
                    Button("Enable all") {
                        store.enableAll()
                    }
                    .buttonStyle(PanelButtonStyle())
                    .disabled(store.disabledBundleIds.isEmpty)
                    .actionTooltip("Enable Loki in all installed apps", enabled: !store.disabledBundleIds.isEmpty)

                    let canDisableAll = !store.apps.isEmpty && store.disabledBundleIds.count < store.apps.count
                    Button("Disable all…") {
                        store.isConfirmingDisableAll = true
                    }
                    .buttonStyle(PanelButtonStyle(isDestructive: true))
                    .disabled(!canDisableAll)
                    .actionTooltip("Disable Loki in all installed apps", enabled: canDisableAll)
                }
            }
        ) {
            SearchFieldWell(
                "Search apps or categories…",
                text: $store.searchQuery,
                clearID: "appsview.search.clear"
            )

            let groups = store.groupedFilteredApps
            if groups.isEmpty {
                VStack(spacing: 10) {
                    Text("No applications match \"\(store.searchQuery)\".")
                        .font(UI.bodyFont)
                        .foregroundStyle(UI.textSecondary)
                    Button("Clear search") {
                        store.searchQuery = ""
                    }
                    .buttonStyle(PanelButtonStyle())
                    .actionTooltip("Clear the application search")
                }
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ForEach(groups, id: \.category.id) { group in
                    AppFilterCategoryCard(category: group.category, apps: group.apps, appStore: store)
                }
            }

            let enabledCount = max(0, store.apps.count - store.disabledBundleIds.count)
            HStack(spacing: 6) {
                StatusDot(isOn: enabledCount > 0)
                Text("\(enabledCount) of \(store.apps.count) applications enabled")
                Spacer()
            }
            .font(UI.secondaryFont.monospacedDigit())
            .foregroundStyle(UI.textSecondary)
        }
        .alert("Disable Loki in all applications?", isPresented: $store.isConfirmingDisableAll) {
            Button("Disable all apps", role: .destructive) { store.disableAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This turns off the floating icon and writing suggestions in all \(store.apps.count) installed applications. You can re-enable all apps anytime.")
        }
        .onAppear {
            store.refreshInstalledApps()
        }
    }

}
