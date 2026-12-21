import SwiftUI

public enum SearchFieldSurface {
    case card
    case inset
    case compact
}

/// Plain search well shared by module libraries and history views.
/// The field remains a native text field so the app's ⌘F focus anchor keeps working.
public struct SearchFieldWell<Accessory: View>: View {
    let placeholder: String
    @Binding var text: String
    let clearID: String
    let clearLabel: String
    let surface: SearchFieldSurface
    @ViewBuilder let accessory: Accessory

    public init(
        _ placeholder: String,
        text: Binding<String>,
        clearID: String,
        clearLabel: String = "Clear search",
        surface: SearchFieldSurface = .card,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.placeholder = placeholder
        self._text = text
        self.clearID = clearID
        self.clearLabel = clearLabel
        self.surface = surface
        self.accessory = accessory()
    }

    @ViewBuilder public var body: some View {
        switch surface {
        case .card:
            fieldContent
                .padding(.horizontal, UI.spaceMD)
                .padding(.vertical, 7)
                .cardSurface()
        case .inset:
            fieldContent
                .padding(.horizontal, UI.spaceMD)
                .frame(height: 36)
                .insetWell(cornerRadius: UI.controlRadius)
        case .compact:
            fieldContent
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                        .fill(UI.surfaceRaised.opacity(0.35))
                        .overlay(
                            RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)
                                .strokeBorder(UI.controlBorder.opacity(0.4), lineWidth: 0.8)
                        )
                )
        }
    }

    private var fieldContent: some View {
        HStack(spacing: UI.spaceSM) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: surface == .compact ? 10 : 13, weight: surface == .compact ? .medium : .regular))
                .foregroundStyle(surface == .compact ? UI.textTertiary : UI.textSecondary)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(surface == .compact ? UI.captionFont : UI.bodyFont)
                .foregroundStyle(UI.textPrimary)
                .searchableFieldAnchor()

            ZStack {
                if !text.isEmpty {
                    ActionIconButton(
                        id: clearID,
                        symbol: "xmark.circle.fill",
                        label: clearLabel
                    ) {
                        text = ""
                    }
                }
            }
            .frame(width: 26, height: 26)
            accessory
        }
    }
}
