import SwiftUI

struct SpellingChoicesView: View {
    let choices: [SpellingChoice]
    @Binding var expanded: NSRange?
    let apply: (SpellingChoice, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(choices) { choice in
                let open = expanded == choice.id
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        expanded = open ? nil : choice.id
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "textformat.abc")
                                .foregroundStyle(UI.writingAccent)
                            Text(choice.word).fontWeight(.semibold)
                            let occurrences = choices.filter { $0.word == choice.word }
                            if occurrences.count > 1, let index = occurrences.firstIndex(of: choice) {
                                Text("\(index + 1) of \(occurrences.count)").foregroundStyle(UI.textSecondary)
                            }
                            Spacer()
                            Text(choice.category).foregroundStyle(UI.textSecondary)
                            Image(systemName: open ? "chevron.up" : "chevron.down")
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                    .actionTooltip("\(choice.category) fixes for \(choice.word)")
                    if open, let explanation = choice.explanation {
                        Text(explanation).foregroundStyle(UI.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if open {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 5)], alignment: .leading, spacing: 5) {
                            ForEach(choice.alternatives, id: \.self) { replacement in
                                Button {
                                    apply(choice, replacement)
                                } label: {
                                    Text(verbatim: replacement)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.horizontal, UI.spaceSM).padding(.vertical, UI.spaceXS)
                                        .insetWell(cornerRadius: UI.keycapRadius)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Replace \(choice.word) with \(replacement)")
                                .actionTooltip("Replace this occurrence of \(choice.word)")
                            }
                        }
                    }
                }
                .font(UI.secondaryFont)
                .foregroundStyle(UI.textPrimary)
                .padding(UI.spaceSM)
                .objectSlip(isUp: true)
            }
        }
    }
}
