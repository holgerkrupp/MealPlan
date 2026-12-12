import SwiftUI
import SwiftData

/// One editable ingredient line. The cook edits it as free text
/// ("200 g Mehl"); it's re-parsed on commit so quantities stay canonical.
@MainActor
struct IngredientRowEditor: View {
    @Bindable var line: DishIngredient
    @Environment(AppState.self) private var appState
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(String(localized: "Ingredient"), text: $text)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }

            HStack(spacing: 8) {
                if let amount = amountPreview {
                    Text(amount)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Menu {
                    Picker(String(localized: "Category"), selection: categoryBinding) {
                        ForEach(IngredientCategory.allCases) { Text($0.localizedName).tag($0) }
                    }
                    Toggle(String(localized: "Usually have"), isOn: pantryBinding)
                    TextField(String(localized: "Custom aisle (optional)"), text: customAisleBinding)
                } label: {
                    Label(String(localized: "Details"), systemImage: "slider.horizontal.3")
                        .font(.caption)
                }
                .buttonStyle(.glass)
            }
            if GermanUnitParser.validity(of: text) != .valid {
                Label(String(localized: "Add an ingredient name"), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .onAppear { if text.isEmpty { text = composedText } }
    }

    private var composedText: String {
        if let raw = line.rawText, !raw.isEmpty { return raw }
        var parts: [String] = []
        if let q = line.quantity {
            parts.append(UnitConversion.format(q.value, locale: .current))
            if let unit = line.displayUnit { parts.append(unit) }
        }
        if let name = line.ingredient?.name { parts.append(name) }
        if let note = line.note, !note.isEmpty { parts.append("(\(note))") }
        return parts.joined(separator: " ")
    }

    private var amountPreview: String? {
        guard let q = line.quantity else { return line.note }
        let s = UnitConversion.string(
            for: q,
            system: appState.unitSystem,
            preferredUnit: line.displayUnit,
            approximate: line.isApproximate,
            ingredientName: line.ingredient?.name,
            roundsAmounts: appState.roundsDisplayedAmounts
        )
        return (s.isApproximate ? "≈ " : "") + s.text
    }

    private var categoryBinding: Binding<IngredientCategory> {
        Binding(
            get: { line.ingredient?.category ?? .other },
            set: { line.ingredient?.category = $0 }
        )
    }

    private var pantryBinding: Binding<Bool> {
        Binding(
            get: { line.ingredient?.isPantryStaple ?? false },
            set: { line.ingredient?.isPantryStaple = $0 }
        )
    }

    private var customAisleBinding: Binding<String> {
        Binding(
            get: { line.ingredient?.customAisleName ?? "" },
            set: { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                line.ingredient?.customAisleName = trimmed.isEmpty ? nil : value
            }
        )
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != line.rawText else { return }
        let parsed = GermanUnitParser.parse(trimmed)
        line.canonicalValue = parsed.quantity?.value
        line.dimension = parsed.quantity?.dimension
        line.displayUnit = parsed.displayUnit
        line.isApproximate = parsed.isApproximate
        line.note = parsed.note
        line.rawText = parsed.rawText
    }
}

#Preview {
    Form {
        ForEach(PreviewData.richDish.sortedIngredients) { line in
            IngredientRowEditor(line: line)
        }
    }
    .environment(AppState.preview)
    .modelContainer(PreviewData.container)
}
