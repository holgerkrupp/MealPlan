import Foundation
import SwiftData

enum IngredientStockConflictField: String, CaseIterable, Identifiable, Sendable {
    case status, amount, bestBefore, location, note

    var id: String { rawValue }
    var localizedName: String {
        switch self {
        case .status: String(localized: "Stock status")
        case .amount: String(localized: "Amount and unit")
        case .bestBefore: String(localized: "Best-before date")
        case .location: String(localized: "Storage location")
        case .note: String(localized: "Pantry note")
        }
    }
}

enum IngredientStockSource: String, CaseIterable, Identifiable, Sendable {
    case canonical, duplicate
    var id: String { rawValue }
}

struct IngredientStockMergeChoices: Equatable, Sendable {
    var sourceByField: [IngredientStockConflictField: IngredientStockSource] = [:]

    subscript(_ field: IngredientStockConflictField) -> IngredientStockSource? {
        get { sourceByField[field] }
        set { sourceByField[field] = newValue }
    }

    func resolves(_ fields: [IngredientStockConflictField]) -> Bool {
        fields.allSatisfy { sourceByField[$0] != nil }
    }
}

/// Combines unambiguous Pantry fields and requires an explicit choice whenever
/// both rows hold different values. Quantities are selected as recorded and
/// are never added together.
enum IngredientStockMerge {
    typealias State = IngredientMergeAuditRecord.InventoryState

    static func hasData(_ ingredient: Ingredient) -> Bool {
        ingredient.inventoryMode != .none
            || ingredient.inventoryQuantity != nil
            || ingredient.inventoryBestBefore != nil
            || ingredient.inventoryStorageLocationRaw != nil
            || !customLocation(ingredient).isEmpty
            || !inventoryNote(ingredient).isEmpty
    }

    static func conflicts(
        canonical: Ingredient,
        duplicate: Ingredient
    ) -> [IngredientStockConflictField] {
        var result: [IngredientStockConflictField] = []
        if hasValue(canonical.inventoryMode) && hasValue(duplicate.inventoryMode),
           canonical.inventoryMode != duplicate.inventoryMode { result.append(.status) }
        if let left = canonical.inventoryQuantity, let right = duplicate.inventoryQuantity,
           left != right { result.append(.amount) }
        if let left = canonical.inventoryBestBefore, let right = duplicate.inventoryBestBefore,
           !Calendar.current.isDate(left, inSameDayAs: right) { result.append(.bestBefore) }
        if hasLocation(canonical), hasLocation(duplicate), !sameLocation(canonical, duplicate) {
            result.append(.location)
        }
        if let left = note(canonical), let right = note(duplicate), left != right { result.append(.note) }
        return result
    }

    static func mergedState(
        canonical: Ingredient,
        duplicate: Ingredient,
        choices: IngredientStockMergeChoices?
    ) throws -> State {
        let conflicts = conflicts(canonical: canonical, duplicate: duplicate)
        if !conflicts.isEmpty, choices?.resolves(conflicts) != true {
            throw IngredientMergeError.stockConflictsUnresolved
        }
        let choices = choices ?? IngredientStockMergeChoices()

        let before = State(canonical)
        var merged = before
        let statusSource = source(for: .status, conflicts: conflicts, choices: choices,
                                  canonicalHasValue: hasValue(canonical.inventoryMode), duplicateHasValue: hasValue(duplicate.inventoryMode))
        merged.modeRaw = selected(statusSource, canonical.inventoryModeRaw, duplicate.inventoryModeRaw)

        let amountSource = source(for: .amount, conflicts: conflicts, choices: choices,
                                  canonicalHasValue: canonical.inventoryQuantity != nil, duplicateHasValue: duplicate.inventoryQuantity != nil)
        let amount = amountSource == .duplicate ? State(duplicate) : before
        merged.quantityValue = amount.quantityValue
        merged.dimensionRaw = amount.dimensionRaw

        let dateSource = source(for: .bestBefore, conflicts: conflicts, choices: choices,
                                canonicalHasValue: canonical.inventoryBestBefore != nil, duplicateHasValue: duplicate.inventoryBestBefore != nil)
        merged.bestBefore = (dateSource == .duplicate ? duplicate : canonical).inventoryBestBefore

        let locationSource = source(for: .location, conflicts: conflicts, choices: choices,
                                   canonicalHasValue: hasLocation(canonical), duplicateHasValue: hasLocation(duplicate))
        let location = locationSource == .duplicate ? State(duplicate) : before
        merged.storageLocationRaw = location.storageLocationRaw
        merged.customStorageLocation = location.customStorageLocation

        let noteSource = source(for: .note, conflicts: conflicts, choices: choices,
                                canonicalHasValue: note(canonical) != nil, duplicateHasValue: note(duplicate) != nil)
        merged.note = (noteSource == .duplicate ? duplicate : canonical).inventoryNote

        if merged != before { merged.updatedAt = .now }
        return merged
    }

    private static func source(
        for field: IngredientStockConflictField,
        conflicts: [IngredientStockConflictField],
        choices: IngredientStockMergeChoices,
        canonicalHasValue: Bool,
        duplicateHasValue: Bool
    ) -> IngredientStockSource {
        if conflicts.contains(field) { return choices[field] ?? .canonical }
        if canonicalHasValue || !duplicateHasValue { return .canonical }
        return .duplicate
    }

    private static func selected(_ source: IngredientStockSource, _ canonical: String, _ duplicate: String) -> String {
        source == .duplicate ? duplicate : canonical
    }

    private static func hasValue(_ mode: InventoryMode) -> Bool { mode != .none }
    private static func note(_ ingredient: Ingredient) -> String? {
        let value = inventoryNote(ingredient)
        return value.isEmpty ? nil : value
    }
    private static func hasLocation(_ ingredient: Ingredient) -> Bool {
        ingredient.inventoryStorageLocationRaw != nil || !customLocation(ingredient).isEmpty
    }
    private static func sameLocation(_ lhs: Ingredient, _ rhs: Ingredient) -> Bool {
        lhs.inventoryStorageLocationRaw == rhs.inventoryStorageLocationRaw
            && customLocation(lhs).localizedCaseInsensitiveCompare(customLocation(rhs)) == .orderedSame
    }
    private static func customLocation(_ ingredient: Ingredient) -> String {
        ingredient.inventoryCustomStorageLocation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    private static func inventoryNote(_ ingredient: Ingredient) -> String {
        ingredient.inventoryNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// A persisted catalogue pair that deserves a person's decision.
///
/// The service deliberately keeps the `IngredientMatchResult` that produced
/// the pair. The cleanup UI can therefore explain the decision using the same
/// matcher as imports and recipe editing, instead of growing a second set of
/// fuzzy-matching rules.
@MainActor
struct IngredientCleanupSuggestion: Identifiable {
    let canonical: Ingredient
    let duplicate: Ingredient
    let match: IngredientMatchResult

    var id: String {
        [canonical.uuid.uuidString, duplicate.uuid.uuidString].sorted().joined(separator: "-")
    }

    var confidence: Double { match.confidence }
    var reasons: [IngredientMatchReason] { match.reasons }

    var canonicalDishes: [Dish] {
        (canonical.dishIngredients ?? [])
            .compactMap(\.dish)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .deduplicatedByUUID()
    }

    var duplicateDishes: [Dish] {
        (duplicate.dishIngredients ?? [])
            .compactMap(\.dish)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .deduplicatedByUUID()
    }

    var categoryDiffers: Bool { canonical.category != duplicate.category }
    var aisleDiffers: Bool { canonical.aisleName != duplicate.aisleName }
    var pantryStatusDiffers: Bool { canonical.isPantryStaple != duplicate.isPantryStaple }
    var stockConflicts: [IngredientStockConflictField] {
        IngredientStockMerge.conflicts(canonical: canonical, duplicate: duplicate)
    }
    var hasStockConflict: Bool { !stockConflicts.isEmpty }
    var nutritionDiffers: Bool {
        canonical.nutritionFacts != duplicate.nutritionFacts
            || canonical.nutritionReference != duplicate.nutritionReference
    }

    var hasMetadataConflict: Bool {
        categoryDiffers || aisleDiffers || pantryStatusDiffers || nutritionDiffers || hasStockConflict
    }

    var isHighConfidenceAndNonConflicting: Bool {
        (match.matchClass == .certain || match.matchClass == .highConfidence) && !hasMetadataConflict
    }
}

extension Array where Element == Dish {
    fileprivate func deduplicatedByUUID() -> [Dish] {
        var seen = Set<UUID>()
        return filter { seen.insert($0.uuid).inserted }
    }
}

/// The small, value-only input used by the cleanup planner. Keeping SwiftData
/// models out of the planner makes grouping deterministic and lets callers
/// compute a complete snapshot away from a SwiftUI render pass.
struct IngredientCleanupEntrySnapshot: Equatable, Sendable {
    let uuid: UUID
    let name: String
    let key: String
    let hasApprovedMarker: Bool
    let modifiedAt: Date
    let usageCount: Int
    let categoryRaw: String
    let aisle: String
    let isPantryStaple: Bool
    let nutritionSignature: String
    let hasInventory: Bool
    let rejectedMatchKeys: Set<String>
}

enum IngredientCleanupGroupReviewReason: String, Sendable, Equatable {
    case stockConflict
    case catalogueConflict
    case explicitlySeparate
}

/// A stable group-level result. The UI can render this without traversing
/// recipe, shopping-list, or matcher relationships for every row.
struct IngredientCleanupGroupPlan: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let entryCount: Int
    let canonicalUUID: UUID
    let duplicateUUIDs: [UUID]
    let automaticMergeUUIDs: [UUID]
    let reviewUUIDs: [UUID]
    let reviewReasons: [IngredientCleanupGroupReviewReason]

    var automaticMergeCount: Int { automaticMergeUUIDs.count }
    var reviewCount: Int { reviewUUIDs.count }
    var hasStockConflict: Bool { reviewReasons.contains(.stockConflict) }
}

enum IngredientCleanupPlanner {
    static func makePlans(
        from entries: [IngredientCleanupEntrySnapshot]
    ) -> [IngredientCleanupGroupPlan] {
        let groups = Dictionary(grouping: entries.filter { !$0.key.isEmpty }, by: \.key)
            .filter { $0.value.count > 1 }

        return groups.keys.sorted().compactMap { key in
            guard let group = groups[key]?.sorted(by: stableOrder) else { return nil }
            guard let canonical = canonical(in: group) else { return nil }
            let duplicates = group.filter { $0.uuid != canonical.uuid }
            let stockCount = group.filter(\.hasInventory).count
            let explicitlySeparate = containsExplicitSeparation(in: group)
            var reasons: [IngredientCleanupGroupReviewReason] = []
            if stockCount > 1 { reasons.append(.stockConflict) }
            if explicitlySeparate { reasons.append(.explicitlySeparate) }

            var automatic: [UUID] = []
            var review: [UUID] = []
            for duplicate in duplicates {
                let catalogueConflict = !metadataMatches(canonical, duplicate)
                if catalogueConflict && !reasons.contains(.catalogueConflict) {
                    reasons.append(.catalogueConflict)
                }
                let safe = stockCount <= 1
                    && !explicitlySeparate
                    && !catalogueConflict
                    && (!duplicate.hasInventory || canonical.hasInventory)
                if safe {
                    automatic.append(duplicate.uuid)
                } else {
                    review.append(duplicate.uuid)
                }
            }

            // A stock conflict is a group decision, not a series of pairwise
            // decisions. Keep every non-canonical row visible for review.
            if stockCount > 1 {
                automatic.removeAll()
                review = duplicates.map(\.uuid)
            }
            return IngredientCleanupGroupPlan(
                id: key,
                displayName: canonical.name,
                entryCount: group.count,
                canonicalUUID: canonical.uuid,
                duplicateUUIDs: duplicates.map(\.uuid),
                automaticMergeUUIDs: automatic,
                reviewUUIDs: review,
                reviewReasons: reasons
            )
        }
    }

    private static func stableOrder(_ lhs: IngredientCleanupEntrySnapshot, _ rhs: IngredientCleanupEntrySnapshot) -> Bool {
        if lhs.hasApprovedMarker != rhs.hasApprovedMarker { return !lhs.hasApprovedMarker }
        if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt < rhs.modifiedAt }
        if lhs.usageCount != rhs.usageCount { return lhs.usageCount > rhs.usageCount }
        return lhs.uuid.uuidString < rhs.uuid.uuidString
    }

    private static func canonical(in group: [IngredientCleanupEntrySnapshot]) -> IngredientCleanupEntrySnapshot? {
        if let stocked = group.filter(\.hasInventory).sorted(by: stableOrder).first, group.filter(\.hasInventory).count == 1 {
            return stocked
        }
        return group.sorted(by: stableOrder).first
    }

    private static func metadataMatches(_ lhs: IngredientCleanupEntrySnapshot, _ rhs: IngredientCleanupEntrySnapshot) -> Bool {
        lhs.categoryRaw == rhs.categoryRaw
            && lhs.aisle == rhs.aisle
            && lhs.nutritionSignature == rhs.nutritionSignature
    }

    private static func containsExplicitSeparation(in group: [IngredientCleanupEntrySnapshot]) -> Bool {
        for (index, first) in group.enumerated() {
            for second in group.dropFirst(index + 1) {
                let firstKey = IngredientMatching.key(for: first.name)
                let secondKey = IngredientMatching.key(for: second.name)
                if first.rejectedMatchKeys.contains(Ingredient.normalize(second.name))
                    || first.rejectedMatchKeys.contains(secondKey)
                    || second.rejectedMatchKeys.contains(Ingredient.normalize(first.name))
                    || second.rejectedMatchKeys.contains(firstKey) {
                    return true
                }
            }
        }
        return false
    }
}

/// Finds catalogue-wide duplicate candidates and applies a confirmed choice.
///
/// Pending suggestions from imports are included even when the current
/// catalogue scan would rank another candidate first. That keeps a person's
/// earlier context visible, while the scan also finds duplicates created by
/// older app versions or backups that never queued a suggestion.
@MainActor
enum IngredientCleanupService {
    static func snapshots(in household: Household?) -> [IngredientCleanupEntrySnapshot] {
        guard let household else { return [] }
        return (household.ingredients ?? []).map { ingredient in
            let energy = ingredient.nutritionEnergyKcal.map { String($0) } ?? ""
            let protein = ingredient.nutritionProteinGrams.map { String($0) } ?? ""
            let carbs = ingredient.nutritionCarbGrams.map { String($0) } ?? ""
            let fat = ingredient.nutritionFatGrams.map { String($0) } ?? ""
            let nutrition = [energy, protein, carbs,
                             fat, ingredient.nutritionReferenceRaw ?? "",
                             ingredient.nutritionSourceRaw ?? ""].joined(separator: "|")
            return IngredientCleanupEntrySnapshot(
                uuid: ingredient.uuid,
                name: ingredient.name,
                key: automaticDuplicateKey(for: ingredient.name),
                hasApprovedMarker: hasApprovedTrailingMarker(ingredient.name),
                modifiedAt: ingredient.modifiedAt,
                usageCount: (ingredient.dishIngredients ?? []).count + (ingredient.shoppingItems ?? []).count,
                categoryRaw: ingredient.categoryRaw,
                aisle: normalizedAisle(ingredient),
                isPantryStaple: ingredient.isPantryStaple,
                nutritionSignature: nutrition,
                hasInventory: IngredientStockMerge.hasData(ingredient),
                rejectedMatchKeys: Set(ingredient.rejectedMatchKeys)
            )
        }
    }

    static func groupPlans(in household: Household?) -> [IngredientCleanupGroupPlan] {
        IngredientCleanupPlanner.makePlans(from: snapshots(in: household))
    }

    /// Adds the older fuzzy/known-vocabulary candidates to the value-only
    /// exact-group snapshot for the review screen. Automatic maintenance does
    /// not call this path, so fuzzy matching never becomes unattended cleanup.
    static func reviewGroupPlans(
        in household: Household?,
        exactPlans: [IngredientCleanupGroupPlan]
    ) -> [IngredientCleanupGroupPlan] {
        guard let household else { return exactPlans }
        var result = exactPlans
        for suggestion in suggestions(in: household) {
            let isAlreadyCovered = exactPlans.contains { plan in
                let ids = Set(plan.duplicateUUIDs + [plan.canonicalUUID])
                return ids.contains(suggestion.canonical.uuid) && ids.contains(suggestion.duplicate.uuid)
            }
            guard !isAlreadyCovered else { continue }
            result.append(IngredientCleanupGroupPlan(
                id: "review-\(suggestion.id)",
                displayName: suggestion.canonical.name,
                entryCount: 2,
                canonicalUUID: suggestion.canonical.uuid,
                duplicateUUIDs: [suggestion.duplicate.uuid],
                automaticMergeUUIDs: [],
                reviewUUIDs: [suggestion.duplicate.uuid],
                reviewReasons: [.catalogueConflict]
            ))
        }
        return result.sorted {
            if $0.id.hasPrefix("review-") != $1.id.hasPrefix("review-") {
                return !$0.id.hasPrefix("review-")
            }
            return $0.id < $1.id
        }
    }

    /// Commits a reviewed set of safe groups in one transaction. The plan is
    /// revalidated against live SwiftData objects immediately before mutation,
    /// so a stale UI snapshot cannot delete a newly changed row.
    @discardableResult
    static func merge(
        _ plans: [IngredientCleanupGroupPlan],
        in household: Household,
        context: ModelContext
    ) throws -> Int {
        guard !plans.isEmpty,
              HouseholdMutationAuthorization.canMutate(household: household) else { return 0 }
        // Synced rows have no unique constraint: a record applied twice can leave
        // two rows with one uuid. Keep the first instead of trapping (#182).
        let ingredientsByID = Dictionary((household.ingredients ?? []).map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        var mergedCount = 0
        try context.transaction {
            for plan in plans where plan.reviewUUIDs.isEmpty {
                guard let canonical = ingredientsByID[plan.canonicalUUID],
                      canonical.household === household else { continue }
                for duplicateID in plan.automaticMergeUUIDs {
                    guard let duplicate = ingredientsByID[duplicateID],
                          duplicate.household === household,
                          (household.ingredients ?? []).contains(where: { $0 === duplicate }),
                          canAutomaticallyMerge(duplicate, into: canonical, household: household)
                    else { continue }
                    let suggestion = IngredientCleanupSuggestion(
                        canonical: canonical,
                        duplicate: duplicate,
                        match: IngredientMatching.result(for: duplicate.name, in: [canonical])
                    )
                    try merge(suggestion, savesChanges: false, context: context)
                    mergedCount += 1
                }
            }
            if mergedCount > 0 { try context.save() }
        }
        return mergedCount
    }

    /// Quietly merges only catalogue duplicates whose names are identical
    /// after the app's conservative normalization, or differ by one trailing
    /// source marker (`*`). This deliberately does not use the fuzzy or
    /// multilingual matcher: uncertain equivalences remain visible for review.
    ///
    /// The pass uses one transaction/save for all selected rows, so a failure
    /// leaves the catalogue ready for a later retry.
    @discardableResult
    static func reconcileObviousDuplicates(
        in household: Household?,
        context: ModelContext,
        limit: Int = 20
    ) throws -> Int {
        guard let household, limit > 0,
              HouseholdMutationAuthorization.canMutate(household: household) else { return 0 }
        // Synced rows have no unique constraint: a record applied twice can leave
        // two rows with one uuid. Keep the first instead of trapping (#182).
        let ingredientsByID = Dictionary((household.ingredients ?? []).map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        let plans = groupPlans(in: household)
        var mergedCount = 0
        try context.transaction {
        for plan in plans {
            guard mergedCount < limit else { break }
            guard plan.reviewUUIDs.isEmpty,
                  let canonical = ingredientsByID[plan.canonicalUUID] else { continue }
            for duplicateID in plan.automaticMergeUUIDs {
                guard mergedCount < limit else { break }
                guard let duplicate = ingredientsByID[duplicateID] else { continue }
                guard (household.ingredients ?? []).contains(where: { $0 === duplicate }),
                      canAutomaticallyMerge(duplicate, into: canonical, household: household)
                else { continue }

                let match = IngredientMatching.result(for: duplicate.name, in: [canonical])
                let suggestion = IngredientCleanupSuggestion(
                    canonical: canonical,
                    duplicate: duplicate,
                    match: match
                )
                try merge(suggestion, savesChanges: false, context: context)
                mergedCount += 1
            }
        }
            if mergedCount > 0 { try context.save() }
        }
        return mergedCount
    }

    static func suggestions(in household: Household?) -> [IngredientCleanupSuggestion] {
        guard let household else { return [] }
        let ingredients = household.ingredients ?? []
        guard ingredients.count > 1 else { return [] }
        let matcher = IngredientMatcher(ingredients: ingredients)
        let ingredientsByUUID = Dictionary(ingredients.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })

        var pairs: [String: (canonical: Ingredient, duplicate: Ingredient)] = [:]

        for source in ingredients {
            for pending in source.pendingMergeSuggestions {
                guard let candidate = ingredientsByUUID[pending.candidateUUID],
                      candidate !== source,
                      !isRejected(source: source, candidate: candidate)
                else { continue }
                let chosen = canonicalAndDuplicate(candidate, source)
                pairs[pairKey(chosen.0, chosen.1)] = chosen
            }

            let equivalentIdentity = IngredientVocabulary.identity(for: source.name)
            let vocabularyCandidates = equivalentIdentity.map { identity in
                ingredients.filter {
                    $0 !== source
                        && IngredientVocabulary.identity(for: $0.name) == identity
                        && !isRejected(source: source, candidate: $0)
                }
            } ?? []
            let result = matcher.result(for: source.name, excluding: source)
            // Group known translations together with exact same-name copies
            // even though the shared matcher now reports the exact name first.
            let candidates = vocabularyCandidates.isEmpty
                ? (result.candidate.map { [$0] } ?? result.candidates)
                : vocabularyCandidates
            let isKnownIdentityGroup = equivalentIdentity != nil
                && candidates.allSatisfy { IngredientVocabulary.identity(for: $0.name) == equivalentIdentity }
            let isSameNameGroup = candidates.allSatisfy {
                IngredientMatching.key(for: $0.name) == IngredientMatching.key(for: source.name)
            }
            if !candidates.isEmpty, isKnownIdentityGroup || isSameNameGroup {
                let group = distinctIngredients([source] + candidates)
                guard let canonical = group.min(by: preferredCanonical) else { continue }
                if canonical !== source {
                    let key = pairKey(canonical, source)
                    pairs[key] = (canonical, source)
                }
                // Exact and vocabulary groups form a star around the oldest
                // row, so a batch merge never contains stale pair references.
                continue
            }
            for candidate in candidates where candidate !== source {
                guard !isRejected(source: source, candidate: candidate) else { continue }
                let chosen = canonicalAndDuplicate(candidate, source)
                let key = pairKey(chosen.0, chosen.1)
                if pairs[key] == nil { pairs[key] = chosen }
            }
        }

        return pairs.values.compactMap { pair in
            guard !isRejected(source: pair.duplicate, candidate: pair.canonical) else { return nil }
            let result = IngredientMatching.result(for: pair.duplicate.name, in: [pair.canonical])
            guard result.matchClass != .noMatch else { return nil }
            return IngredientCleanupSuggestion(
                canonical: pair.canonical,
                duplicate: pair.duplicate,
                match: result
            )
        }
        .sorted {
            if $0.confidence != $1.confidence { return $0.confidence > $1.confidence }
            return $0.duplicate.name.localizedCaseInsensitiveCompare($1.duplicate.name) == .orderedAscending
        }
    }

    static func highConfidenceNonConflicting(in household: Household?) -> [IngredientCleanupSuggestion] {
        suggestions(in: household).filter(\.isHighConfidenceAndNonConflicting)
    }

    /// Whether a proposed row deletion can preserve its links through an
    /// unattended audited merge. This deliberately excludes fuzzy and
    /// multilingual matches, even when they would qualify for manual review.
    static func isSafeForAutomaticMerge(
        _ suggestion: IngredientCleanupSuggestion,
        in household: Household
    ) -> Bool {
        automaticDuplicateKey(for: suggestion.canonical.name)
                == automaticDuplicateKey(for: suggestion.duplicate.name)
            && canAutomaticallyMerge(suggestion.duplicate, into: suggestion.canonical, household: household)
    }

    /// Deletes only the proposed duplicate. Recipe lines and shopping items
    /// remain intact with their existing text and amounts; they become
    /// unlinked only after the user has confirmed the impact in the UI.
    static func deleteDuplicateKeepingUnlinkedUses(
        _ suggestion: IngredientCleanupSuggestion,
        context: ModelContext
    ) throws {
        let duplicate = suggestion.duplicate
        let canonical = suggestion.canonical
        guard duplicate !== canonical else { throw IngredientMergeError.sameIngredient }
        guard let household = canonical.household,
              household === duplicate.household,
              (household.ingredients ?? []).contains(where: { $0 === duplicate })
        else { throw IngredientMergeError.differentHouseholds }

        for line in duplicate.dishIngredients ?? [] { line.ingredient = nil }
        for item in duplicate.shoppingItems ?? [] { item.ingredient = nil }
        context.delete(duplicate)
        try context.save()
    }

    static func keepSeparate(_ suggestion: IngredientCleanupSuggestion) {
        IngredientIdentity.rejectMatch(
            named: suggestion.duplicate.name,
            for: suggestion.canonical,
            on: suggestion.duplicate
        )
    }

    @discardableResult
    static func merge(
        _ suggestion: IngredientCleanupSuggestion,
        canonicalName: String? = nil,
        stockChoices: IngredientStockMergeChoices? = nil,
        savesChanges: Bool = true,
        context: ModelContext
    ) throws -> Ingredient {
        try IngredientMergeService.merge(
            duplicate: suggestion.duplicate,
            into: suggestion.canonical,
            canonicalName: canonicalName,
            stockChoices: stockChoices,
            savesChanges: savesChanges,
            context: context
        )
        return suggestion.canonical
    }

    private static func pairKey(_ canonical: Ingredient, _ duplicate: Ingredient) -> String {
        [canonical.uuid.uuidString, duplicate.uuid.uuidString].sorted().joined(separator: "-")
    }

    private static func canonicalAndDuplicate(_ lhs: Ingredient, _ rhs: Ingredient) -> (Ingredient, Ingredient) {
        // Keep the established catalogue row as canonical. A misspelled row
        // is often the one with usage because it came from an import, so
        // preferring relationship count would discard the older row's name
        // and curated metadata precisely when cleanup is meant to preserve it.
        return preferredCanonical(lhs, rhs) ? (lhs, rhs) : (rhs, lhs)
    }

    private static func preferredCanonical(_ lhs: Ingredient, _ rhs: Ingredient) -> Bool {
        if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt < rhs.modifiedAt }
        let lhsUsage = (lhs.dishIngredients ?? []).count + (lhs.shoppingItems ?? []).count
        let rhsUsage = (rhs.dishIngredients ?? []).count + (rhs.shoppingItems ?? []).count
        if lhsUsage != rhsUsage { return lhsUsage > rhsUsage }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    private static func automaticDuplicateKey(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if hasApprovedTrailingMarker(trimmed) {
            return Ingredient.normalize(String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return Ingredient.normalize(trimmed)
    }

    private static func hasApprovedTrailingMarker(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("*") else { return false }
        let base = String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        return !base.isEmpty && !base.hasSuffix("*")
    }

    private static func canAutomaticallyMerge(
        _ duplicate: Ingredient,
        into canonical: Ingredient,
        household: Household
    ) -> Bool {
        guard duplicate !== canonical,
              duplicate.household === household,
              canonical.household === household,
              !duplicate.rejectsMatch(for: canonical.name),
              !canonical.rejectsMatch(for: duplicate.name)
        else { return false }

        let firstKey = IngredientMatching.key(for: canonical.name)
        let secondKey = IngredientMatching.key(for: duplicate.name)
        guard !(household.matchRules ?? []).contains(where: {
            $0.kind == .keepSeparate && $0.applies(to: firstKey, and: secondKey)
        }) else { return false }

        // Preserve curated catalogue distinctions for human review. Pantry
        // status is intentionally excluded: the merge path ORs that flag so a
        // stocked row cannot lose the household's staple intent.
        guard canonical.category == duplicate.category,
              normalizedAisle(canonical) == normalizedAisle(duplicate),
              canonical.nutritionFacts == duplicate.nutritionFacts,
              canonical.nutritionReference == duplicate.nutritionReference,
              canonical.nutritionSourceRaw == duplicate.nutritionSourceRaw
        else { return false }

        // One meaningful inventory row is safe: it becomes the canonical
        // owner. A duplicate with inventory is never silently discarded.
        return !IngredientStockMerge.hasData(duplicate)
    }

    private static func containsExplicitSeparation(in ingredients: [Ingredient], household: Household) -> Bool {
        for (index, first) in ingredients.enumerated() {
            for second in ingredients.dropFirst(index + 1) {
                let firstKey = IngredientMatching.key(for: first.name)
                let secondKey = IngredientMatching.key(for: second.name)
                if first.rejectsMatch(for: second.name) || second.rejectsMatch(for: first.name) {
                    return true
                }
                if (household.matchRules ?? []).contains(where: {
                    $0.kind == .keepSeparate && $0.applies(to: firstKey, and: secondKey)
                }) {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizedAisle(_ ingredient: Ingredient) -> String {
        ingredient.customAisleName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }

    private static func distinctIngredients(_ ingredients: [Ingredient]) -> [Ingredient] {
        var seen = Set<ObjectIdentifier>()
        return ingredients.filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private static func isRejected(source: Ingredient, candidate: Ingredient) -> Bool {
        source.rejectsMatch(for: candidate.name) || candidate.rejectsMatch(for: source.name)
    }
}
