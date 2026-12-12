import SwiftUI

/// Edits the existing portable newline-delimited recipe text. No second
/// persisted step structure is introduced, so Cooking Mode keeps its current
/// parsing and timer semantics.
@MainActor
struct CookingStepsEditor: View {
    @Binding var recipeText: String
    @State private var steps: [String]

    init(recipeText: Binding<String>) {
        _recipeText = recipeText
        let parsed = CookingRecipe.steps(from: recipeText.wrappedValue).map(\.text)
        _steps = State(initialValue: parsed.isEmpty ? [""] : parsed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "One step per line"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ForEach(steps.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: "\(index + 1)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 22, alignment: .trailing)
                        .padding(.top, 9)
                    TextField(String(localized: "Describe this step"), text: binding(at: index), axis: .vertical)
                        .lineLimit(1...4)
                    Menu {
                        Button(String(localized: "Insert step below"), systemImage: "plus") { steps.insert("", at: index + 1); sync() }
                        Button(String(localized: "Move up"), systemImage: "arrow.up") { move(index, by: -1) }.disabled(index == 0)
                        Button(String(localized: "Move down"), systemImage: "arrow.down") { move(index, by: 1) }.disabled(index == steps.count - 1)
                        Divider()
                        Button(String(localized: "Delete step"), systemImage: "trash", role: .destructive) { delete(index) }.disabled(steps.count == 1)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel(String(localized: "Step actions"))
                    }
                }
            }
            Button(String(localized: "Add step"), systemImage: "plus") { steps.append(""); sync() }
                .buttonStyle(.glass)
        }
    }

    private func binding(at index: Int) -> Binding<String> {
        Binding(get: { steps[index] }, set: { steps[index] = $0; sync() })
    }

    private func move(_ index: Int, by offset: Int) {
        let destination = index + offset
        guard steps.indices.contains(destination) else { return }
        steps.swapAt(index, destination)
        sync()
    }

    private func delete(_ index: Int) {
        guard steps.count > 1 else { return }
        steps.remove(at: index)
        sync()
    }

    private func sync() {
        recipeText = steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

@MainActor
struct NaturalDurationField: View {
    let title: String
    @Binding var minutes: Int?
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            #if os(iOS)
            .keyboardType(.numbersAndPunctuation)
            #endif
            .onAppear { text = minutes.map(Self.display) ?? "" }
            .onChange(of: text) { _, value in minutes = Self.parse(value) }
            .frame(maxWidth: .infinity)
    }

    private static func display(_ value: Int) -> String { "\(value) min" }

    private static func parse(_ raw: String) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        let normalized = value.replacingOccurrences(of: ",", with: ".")
        if let hours = normalized.split(separator: "h").first,
           let hourValue = Double(hours.trimmingCharacters(in: .whitespaces)),
           let minutePart = normalized.split(separator: "h").dropFirst().first,
           let minuteValue = Double(minutePart.replacingOccurrences(of: "min", with: "").trimmingCharacters(in: .whitespaces)) {
            return Int((hourValue * 60 + minuteValue).rounded())
        }
        if let number = Double(normalized.replacingOccurrences(of: "minutes", with: "").replacingOccurrences(of: "minute", with: "").replacingOccurrences(of: "min", with: "").trimmingCharacters(in: .whitespaces)) {
            return Int(number.rounded())
        }
        return nil
    }
}
