import Foundation

/// A value-only ingredient entry used while a recipe is being edited.
/// Keeping this separate from SwiftData makes multiline entry and cancellation
/// safe: parsing never inserts a catalogue object or saves a model context.
struct IngredientEntryDraft: Equatable, Sendable {
    let id: UUID
    var rawText: String
    var isValid: Bool
    var validation: IngredientLineValidity

    init(id: UUID = UUID(), rawText: String) {
        self.id = id
        self.rawText = rawText
        self.validation = GermanUnitParser.validity(of: rawText)
        let heading = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: .punctuationCharacters)
        self.isValid = validation == .valid && !["zutaten", "ingredients", "ingredient list"].contains(heading)
    }
}

enum IngredientEntryDrafts {
    /// Splits pasted text without treating decimal commas or commas in notes
    /// as separators. Bullets and numbered-list prefixes are presentation,
    /// not part of the stored recipe wording.
    static func splitLines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { line in
            var value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            value = value.replacingOccurrences(
                of: #"^(?:[-*•‣▪◦]|\d+[.)])\s+"#,
                with: "",
                options: .regularExpression
            )
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
    }

    static func drafts(from pastedText: String) -> [IngredientEntryDraft] {
        splitLines(pastedText).map { IngredientEntryDraft(rawText: $0) }
    }

    /// Returns the pending text only when it names an ingredient. Invalid
    /// text remains visible for correction instead of becoming a catalogue row.
    static func flushPending(_ text: String) -> IngredientEntryDraft? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return IngredientEntryDraft(rawText: value)
    }

    static func resequence(_ lines: [DishIngredient]) {
        for (index, line) in lines.enumerated() {
            line.sortIndex = index
            line.modifiedAt = .now
        }
    }

    static func reordered(_ lines: [DishIngredient], movingOffsets offsets: IndexSet, to destination: Int) -> [DishIngredient] {
        var result = lines
        let moving = offsets.sorted().map { result[$0] }
        for index in offsets.sorted(by: >) { result.remove(at: index) }
        let removedBeforeDestination = offsets.filter { $0 < destination }.count
        let insertion = max(0, min(result.count, destination - removedBeforeDestination))
        result.insert(contentsOf: moving, at: insertion)
        resequence(result)
        return result
    }
}

/// Suggestions are deliberately names only. Choosing one is a draft decision;
/// callers must still perform the explicit save/identity decision later.
@MainActor
enum IngredientEntrySuggestions {
    static func names(for query: String, in householdIngredients: [Ingredient], limit: Int = 5) -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let parsed = GermanUnitParser.parse(query)
        let name = parsed.name
        let result = IngredientMatching.result(for: name, in: householdIngredients)
        let candidates = result.candidates.isEmpty ? householdIngredients : result.candidates
        return candidates
            .filter { $0.name.localizedCaseInsensitiveContains(name) || $0.normalizedName.contains(Ingredient.normalize(name)) }
            .prefix(limit)
            .map(\.name)
    }
}
