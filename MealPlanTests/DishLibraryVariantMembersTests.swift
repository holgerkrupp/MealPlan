import Foundation
import SwiftData
import Testing
@testable import MealPlan

/// The variant-group fetch runs against a real SQLite store: a predicate that
/// Core Data cannot turn into SQL aborts the process instead of throwing.
@MainActor
@Suite(.serialized)
struct DishLibraryVariantMembersTests {
    @Test func fetchesOnlyRequestedGroupsOfTheHousehold() throws {
        let (container, directory) = try makeTestModelContainer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = container.mainContext

        let household = Household(name: "Home")
        let otherHousehold = Household(name: "Other")
        context.insert(household)
        context.insert(otherHousehold)

        let wanted = UUID()
        let unwanted = UUID()
        func dish(_ name: String, group: UUID?, in owner: Household) -> Dish {
            let dish = Dish(name: name)
            dish.variantGroupID = group
            dish.household = owner
            context.insert(dish)
            return dish
        }
        let a = dish("Curry A", group: wanted, in: household)
        let b = dish("Curry B", group: wanted, in: household)
        _ = dish("Soup", group: unwanted, in: household)
        _ = dish("Plain", group: nil, in: household)
        _ = dish("Curry C", group: wanted, in: otherHousehold)
        try context.save()

        let householdID = household.uuid
        for sort in [DishFilter.Sort.alphabetical, .recentlyAdded, .mostCooked, .leastRecentlyCooked, .mostServings] {
            let result = try context.fetch(DishLibraryVariantMembers.descriptor(
                groupIDs: [wanted],
                householdID: householdID,
                sort: sort
            ))
            #expect(Set(result.map(\.uuid)) == [a.uuid, b.uuid])
        }
    }
}
