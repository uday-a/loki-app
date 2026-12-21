import AppKit
import SwiftUI

/// Header block used at the top of every page: large title, one-line
/// gray subtitle, optional trailing action.
public struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    var symbol: String? = nil
    var tint: Color? = nil
    @ViewBuilder var trailing: Trailing

    public init(
        title: String,
        subtitle: String,
        symbol: String? = nil,
        tint: Color? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.tint = tint
        self.trailing = trailing()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                heading.frame(minWidth: 240, idealWidth: 360, maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 12)
                trailing.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 14) {
                heading
                trailing
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(tint ?? UI.iconGray)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(UI.pageTitleFont)
                    .foregroundStyle(UI.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(subtitle)
                .font(UI.secondaryFont)
                .foregroundStyle(UI.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Two related groups share the taller intrinsic height in columns and remain
/// in reading order with natural heights when the detail pane narrows.
struct OverviewColumns<Primary: View, Secondary: View>: View {
    var primaryFraction: CGFloat = 0.58
    @ViewBuilder var primary: Primary
    @ViewBuilder var secondary: Secondary

    var body: some View {
        OverviewColumnLayout(primaryFraction: primaryFraction) {
            VStack(alignment: .leading, spacing: UI.spaceLG) { primary }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: UI.spaceLG) { secondary }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct OverviewColumnLayout: Layout {
    let primaryFraction: CGFloat
    private let gap = UI.spaceLG

    private func columnWidths(in width: CGFloat) -> (primary: CGFloat, secondary: CGFloat)? {
        let first = ((width - gap) * primaryFraction).rounded(.down)
        let second = width - first - gap
        guard min(first, second) >= 270 else { return nil }
        return (first, second)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? UI.contentMaxWidth
        let columns = columnWidths(in: width)
        let first = subviews[0].sizeThatFits(.init(width: columns?.primary ?? width, height: nil))
        let second = subviews[1].sizeThatFits(.init(width: columns?.secondary ?? width, height: nil))
        let height = columns == nil ? first.height + gap + second.height : max(first.height, second.height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columnWidths(in: bounds.width)
        let firstWidth = columns?.primary ?? bounds.width
        let secondWidth = columns?.secondary ?? bounds.width
        let firstNatural = subviews[0].sizeThatFits(.init(width: firstWidth, height: nil))
        let secondNatural = subviews[1].sizeThatFits(.init(width: secondWidth, height: nil))
        let sharedHeight = columns.map { _ in max(firstNatural.height, secondNatural.height) }
        let first = ProposedViewSize(width: firstWidth, height: sharedHeight)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: first)
        var next = bounds.origin
        if let columns {
            next.x += columns.primary + gap
        } else {
            next.y += firstNatural.height + gap
        }
        subviews[1].place(at: next, anchor: .topLeading,
                          proposal: .init(width: secondWidth, height: sharedHeight))
    }
}

/// Keeps cards readable as the detail pane narrows, using fewer columns when needed.
struct AdaptiveCardGrid<Content: View>: View {
    var minimumColumnWidth: CGFloat = 420
    var maximumColumns: Int = 2
    var spacing: CGFloat = UI.sectionSpacing
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((1...maximumColumns).reversed(), id: \.self) { count in
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .topLeading), count: count),
                    alignment: .leading,
                    spacing: spacing
                ) {
                    content
                }
                .frame(minWidth: count == 1 ? 0 : minimumColumnWidth * CGFloat(count) + spacing * CGFloat(count - 1))
            }
        }
    }
}

/// Shared page scaffold with a sticky top header (title + subtitle + optional
/// trailing action) and a vertically scrolling, horizontally centered content column.
public struct DetailPageScaffold<Trailing: View, Content: View>: View {
    let title: String
    let subtitle: String
    var symbol: String? = nil
    /// Page colour: row icons on this page take it (design system §1). nil = grey.
    var tint: Color? = nil
    var isFullWidth: Bool = true
    var scrollable: Bool = true
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    private var navigation: AnyView?
    private var scrollSelection: String?

    func pageNavigation<Bar: View>(selection: String, @ViewBuilder bar: () -> Bar) -> Self {
        var page = self
        page.navigation = AnyView(bar())
        page.scrollSelection = selection
        return page
    }

    public init(
        title: String,
        subtitle: String,
        symbol: String? = nil,
        tint: Color? = nil,
        isFullWidth: Bool = true,
        scrollable: Bool = true,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol ?? MainSection.allCases.first(where: { $0.title == title })?.symbolName
        self.tint = tint
        self.isFullWidth = isFullWidth
        self.scrollable = scrollable
        self.trailing = trailing()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: UI.spaceMD) {
                PageHeader(title: title, subtitle: subtitle, symbol: symbol, tint: tint) {
                    trailing
                }
                if let navigation { navigation }
            }
            .frame(maxWidth: isFullWidth ? .infinity : UI.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, isFullWidth ? 24 : 32)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: isFullWidth ? .leading : .center)
            .background(UI.panelFill)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(UI.hairline)
                    .frame(height: 1)
            }

            if scrollable {
                ScrollView {
                    VStack(alignment: .leading, spacing: UI.sectionSpacing) {
                        content
                    }
                    .frame(minWidth: 0, maxWidth: isFullWidth ? .infinity : UI.contentMaxWidth, alignment: .leading)
                    .padding(.horizontal, isFullWidth ? 24 : 32)
                    .padding(.top, 20)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: isFullWidth ? .leading : .center)
                }
                .id(scrollSelection)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .frame(minWidth: 0, maxWidth: isFullWidth ? .infinity : UI.contentMaxWidth, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, isFullWidth ? 24 : 32)
                .padding(.top, 20)
                .padding(.bottom, UI.spaceLG)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isFullWidth ? .topLeading : .top)
            }
        }
        .ignoresSafeArea(edges: .top)
        .pageBackground()
        .environment(\.pageTint, tint)
    }
}

struct ModuleLeadSurface: ViewModifier {
    @Environment(\.pageTint) private var tint

    func body(content: Content) -> some View {
        content
            .padding(UI.spaceXL)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                let surface = RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
                surface.fill(UI.tileFill)
                if let tint { surface.fill(tint.opacity(0.055)) }
            }
            // The same hairline every other card has, so the most important surface isn't the only flat one.
            .overlay(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous).strokeBorder(UI.hairline))
    }
}

private struct PageTintKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

public extension EnvironmentValues {
    /// The current page's colour; row icons use it (grey when nil).
    var pageTint: Color? {
        get { self[PageTintKey.self] }
        set { self[PageTintKey.self] = newValue }
    }
}

/// Groups supporting content without putting a second surface around charts or controls.
struct ModuleSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content
    @Environment(\.pageTint) private var tint

    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            HStack(spacing: UI.spaceSM) {
                Image(systemName: symbol).foregroundStyle(tint ?? UI.iconGray).accessibilityHidden(true)
                Text(title).accessibilityAddTraits(.isHeader)
            }
            .font(UI.titleFont)
            .foregroundStyle(UI.textPrimary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Makes the disclosure header one button while presenting a native disclosure to assistive technology.
struct FullWidthDisclosureStyle: DisclosureGroupStyle {
    let tooltip: String
    var headerPadding: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        func toggle() {
            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                configuration.isExpanded.toggle()
            }
        }

        return VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: UI.spaceSM) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(UI.textSecondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    configuration.label
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(headerPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .actionTooltip(tooltip)
            .accessibilityRepresentation {
                DisclosureGroup(isExpanded: configuration.$isExpanded) {
                    EmptyView()
                } label: {
                    configuration.label
                        .accessibilityElement(children: .combine)
                        .accessibilityAction { toggle() }
                }
                .disclosureGroupStyle(.automatic)
            }

            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

/// Exposes the current setting while keeping its less frequent controls within reach.
struct ModuleDisclosure<Content: View>: View {
    let title: String
    let symbol: String
    let summary: String
    @ViewBuilder let content: Content
    @State private var expanded = false
    @Environment(\.pageTint) private var tint

    init(_ title: String, symbol: String, summary: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.content = content()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: UI.spaceMD) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, UI.spaceMD)
                .padding(.bottom, UI.spaceMD)
        } label: {
            // Same tinted symbol as ModuleSection headers; the summary is often words, so tabular digits, not mono.
            let label = Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint ?? UI.iconGray)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: UI.spaceMD) {
                    label.font(UI.bodyMediumFont)
                    Spacer(minLength: UI.spaceSM)
                    Text(summary).font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    label.font(UI.bodyMediumFont)
                    Text(summary).font(UI.secondaryFont.monospacedDigit()).foregroundStyle(UI.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disclosureGroupStyle(FullWidthDisclosureStyle(
            tooltip: (expanded ? "Collapse " : "Expand ") + title.prefix(1).lowercased() + title.dropFirst(),
            headerPadding: UI.spaceMD
        ))
        .cardSurface()      // the same 12 pt card with a hairline as the sections beside it
    }
}

/// A titled section: Apple HIG sentence-case semibold title above one grouped panel.
public struct SectionCard<Content: View>: View {
    let title: String?
    let symbol: String?
    let footer: String?
    let fillHeight: Bool
    @ViewBuilder var content: Content
    @Environment(\.pageTint) private var tint

    /// `symbol`: a tinted icon before the title, the same header as ModuleSection.
    public init(title: String? = nil, symbol: String? = nil, footer: String? = nil, fillHeight: Bool = false,
                @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.footer = footer
        self.fillHeight = fillHeight
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: UI.spaceMD) {
            if let title {
                HStack(spacing: UI.spaceSM) {
                    if let symbol {
                        Image(systemName: symbol).foregroundStyle(tint ?? UI.iconGray).accessibilityHidden(true)
                    }
                    Text(title).accessibilityAddTraits(.isHeader)
                }
                .font(UI.titleFont)
                .foregroundStyle(UI.textPrimary)
            }
            content
            if let footer {
                Text(footer)
                    .font(UI.secondaryFont)
                    .foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(UI.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .cardSurface()
    }
}

/// A module or preference on/off switch, shared across page headers and
/// settings rows so the label, tooltip, accessibility name, and native switch
/// treatment stay consistent.
public struct ModuleSwitch: View {
    let label: String
    @Binding var isOn: Bool
    let tooltip: String?

    public init(_ label: String, isOn: Binding<Bool>, tooltip: String? = nil) {
        self.label = label
        self._isOn = isOn
        self.tooltip = tooltip
    }

    public var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(LokiSwitchToggleStyle())
            .actionTooltip(tooltip ?? "Turn \(label) on or off")
            .accessibilityLabel(label)
    }
}

/// First card on every module page: what the module is doing right now and
/// its one main action. `live` holds content shown only while it's active
/// (level meter, countdown, transcript) — nothing decorative at rest.
public struct ModuleStatusCard<Object: View, Actions: View, Live: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var object: Object
    @ViewBuilder var actions: Actions
    @ViewBuilder var live: Live

    /// `object` is the module's object (its key, its cup): its form is the
    /// module's state, as in the menu bar popover.
    public init(title: String, detail: String,
                @ViewBuilder object: () -> Object,
                @ViewBuilder actions: () -> Actions = { EmptyView() },
                @ViewBuilder live: () -> Live = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.object = object()
        self.actions = actions()
        self.live = live()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: UI.rowSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: UI.rowSpacing) {
                    summary
                    Spacer(minLength: 8)
                    HStack(spacing: UI.spaceSM) { actions }.fixedSize()
                }
                VStack(alignment: .leading, spacing: UI.spaceMD) {
                    summary
                    HStack(spacing: UI.spaceSM) { actions }
                }
            }
            live
        }
        .padding(UI.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var summary: some View {
        HStack(spacing: UI.spaceMD) {
            object.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(UI.titleFont.monospacedDigit())
                    .foregroundStyle(UI.textPrimary)
                Text(detail).font(UI.secondaryFont.monospacedDigit())
                    .foregroundStyle(UI.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Keep every destination available when a segmented control outgrows its window.
struct PageTabs<Item: Identifiable & Hashable>: View {
    let label: String
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker.pickerStyle(.segmented).tint(UI.nativeSegmentTint).fixedSize()
            HStack(spacing: UI.spaceSM) {
                Text("View").foregroundStyle(UI.textSecondary)
                picker.pickerStyle(.menu)
            }
        }
        .accessibilityLabel(label)
        .actionTooltip(label)
    }

    private var picker: some View {
        Picker(label, selection: $selection) {
            ForEach(items) { item in
                Text(title(item)).monospacedDigit().tag(item)
            }
        }
        .labelsHidden()
    }
}

/// Single-choice pills (tones, durations): the selected one is a solid
/// light pill, the rest quiet.
public struct ChoicePills<Item: Identifiable>: View {
    let items: [Item]
    let title: (Item) -> String
    let icon: ((Item) -> String?)?
    let isSelected: (Item) -> Bool
    let select: (Item) -> Void
    let tooltip: ((Item) -> String)?
    let accessibilityTitle: ((Item) -> String)?

    public init(
        _ items: [Item],
        title: @escaping (Item) -> String,
        icon: ((Item) -> String?)? = nil,
        isSelected: @escaping (Item) -> Bool,
        select: @escaping (Item) -> Void,
        tooltip: ((Item) -> String)? = nil,
        accessibilityTitle: ((Item) -> String)? = nil   // spoken name when the pill shows a short form ("15m")
    ) {
        self.items = items
        self.title = title
        self.icon = icon
        self.isSelected = isSelected
        self.select = select
        self.tooltip = tooltip
        self.accessibilityTitle = accessibilityTitle
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A recessed track; the chosen option is a raised key in it.
    public var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let selected = isSelected(item)
                Button {
                    select(item)
                } label: {
                    HStack(spacing: 4.5) {
                        if let iconName = icon?(item) {
                            Image(systemName: iconName)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .imageScale(.small)
                        }
                        Text(title(item))
                            .font(.system(size: 12, weight: selected ? .semibold : .medium).monospacedDigit())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, UI.spaceXS)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: UI.keycapRadius, style: .continuous)       // track 8 − 2 pt inset
                                .fill(UI.selectedSegmentFill)
                                .shadow(color: UI.keyLedge, radius: 1, x: 0, y: 1)   // the key's side
                                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        }
                    }
                    .foregroundStyle(selected ? UI.selectedSegmentText : UI.textSecondary)
                    .contentShape(Rectangle())
                    .animation(reduceMotion ? nil : UI.Motion.standard, value: selected)
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityLabel(accessibilityTitle?(item) ?? title(item))
                .actionTooltip(tooltip?(item) ?? "", enabled: tooltip != nil)
            }
        }
        .padding(2)
        .insetWell(cornerRadius: UI.controlRadius)
    }
}

/// Full-width row hover highlight modifier so wide rows clearly connect left
/// labels/icons to right-aligned switches and actions.
private struct InteractiveRowHoverModifier: ViewModifier {
    let horizontalInset: CGFloat
    let verticalInset: CGFloat
    let cornerRadius: CGFloat

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, verticalInset)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHovered ? UI.hoverFill : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(isHovered ? UI.controlBorder : Color.clear, lineWidth: 0.75)
                    )
            }
            .padding(.horizontal, -horizontalInset)
            .padding(.vertical, -verticalInset)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                    isHovered = hovering
                }
            }
    }
}

public extension View {
    /// Highlights a full-width row on pointer hover without shifting layout geometry.
    func interactiveRowHover(
        horizontalInset: CGFloat = 8,
        verticalInset: CGFloat = 4,
        cornerRadius: CGFloat = UI.controlRadius
    ) -> some View {
        modifier(
            InteractiveRowHoverModifier(
                horizontalInset: horizontalInset,
                verticalInset: verticalInset,
                cornerRadius: cornerRadius
            )
        )
    }
}

/// Standard settings row: leading icon, label, optional inline `ⓘ` tooltip badge, and trailing control.
public struct IconRow<Control: View>: View {
    let icon: String
    let label: String
    let info: String?
    @ViewBuilder var control: Control

    @State private var isHovered = false
    @Environment(\.pageTint) private var pageTint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(icon: String, label: String, info: String? = nil, @ViewBuilder control: () -> Control) {
        self.icon = icon
        self.label = label
        self.info = info
        self.control = control()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: UI.rowSpacing) {
                rowLabel.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 12)
                control.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 10) {
                rowLabel
                control.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, UI.spaceSM)
        .padding(.vertical, UI.spaceXS)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? UI.hoverFill : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isHovered ? UI.controlBorder : Color.clear, lineWidth: 0.75)
                )
        }
        .padding(.horizontal, -8)
        .padding(.vertical, -4)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : UI.Motion.quick) {
                isHovered = hovering
            }
        }
    }
    private var rowLabel: some View {
        HStack(spacing: UI.rowSpacing) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .imageScale(.medium)
                .foregroundStyle(pageTint ?? UI.iconGray)
                .frame(width: 20, alignment: .center)
            HStack(spacing: 5) {
                Text(label)
                    .font(UI.bodyFont)
                    .foregroundStyle(UI.textPrimary)
                if let info { InfoBadge(text: info) }
            }
        }
    }

}
