import XCTest
@testable import MealPlan

final class ReadOnlyMCPDomainTests: XCTestCase {
    func testEveryReadPassesAuthorizedHouseholdAndDoesNotMutateSource() async throws {
        let householdID = UUID()
        let source = MCPReadTestSource()
        let tools = MCPReadOnlyTools(
            authorization: MCPReadAuthorization(householdID: householdID, scopes: [.mealPlan, .groceryLists], isActiveMember: true, isAccountCurrent: true),
            dataSource: source
        )

        _ = try await tools.getMealPlan(startDate: .now, endDate: .now)
        _ = try await tools.listGroceryLists()
        let requestedHouseholds = await source.requestedHouseholds
        XCTAssertEqual(requestedHouseholds, [householdID, householdID])
        let writeCount = await source.writeCount
        XCTAssertEqual(writeCount, 0)
    }

    func testInactiveMemberCannotReadEvenWhenScopeWasGranted() async {
        let source = MCPReadTestSource()
        let tools = MCPReadOnlyTools(
            authorization: MCPReadAuthorization(householdID: UUID(), scopes: [.mealPlan], isActiveMember: false, isAccountCurrent: true),
            dataSource: source
        )
        do {
            _ = try await tools.getMealPlan(startDate: .now, endDate: .now)
            XCTFail("Expected authorization failure")
        } catch let error as MCPReadError {
            XCTAssertEqual(error, .unauthorized)
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    func testMealPlanRangeIsBoundedAndDishSearchIsExplicitlyOptIn() async {
        let source = MCPReadTestSource()
        let tools = MCPReadOnlyTools(
            authorization: MCPReadAuthorization(householdID: UUID(), scopes: [.mealPlan], isActiveMember: true, isAccountCurrent: true),
            dataSource: source
        )
        do {
            _ = try await tools.getMealPlan(startDate: .now, endDate: Calendar.current.date(byAdding: .day, value: 31, to: .now)!)
            XCTFail("Expected bounded range failure")
        } catch let error as MCPReadError {
            XCTAssertEqual(error, .dateRangeTooLarge)
        } catch { XCTFail("Unexpected error: \(error)") }
        do {
            _ = try await tools.searchDishes(query: "pasta")
            XCTFail("Expected scope failure")
        } catch let error as MCPReadError {
            XCTAssertEqual(error, .scopeNotEnabled)
        } catch { XCTFail("Unexpected error: \(error)") }
    }
}

private actor MCPReadTestSource: MCPReadOnlyDataSource {
    var requestedHouseholds: [UUID] = []
    var writeCount = 0

    func mealPlan(householdID: UUID, request: MCPMealPlanRequest) async throws -> MCPMealPlan {
        requestedHouseholds.append(householdID)
        return MCPMealPlan(householdID: householdID, startDate: request.startDate, endDate: request.endDate, days: [])
    }
    func groceryLists(householdID: UUID) async throws -> [MCPGroceryListSummary] {
        requestedHouseholds.append(householdID)
        return []
    }
    func groceryList(householdID: UUID, listID: UUID, uncheckedOnly: Bool) async throws -> MCPGroceryList {
        requestedHouseholds.append(householdID)
        return MCPGroceryList(id: listID, name: "Test", isGenerated: false, rangeStart: nil, rangeEnd: nil, items: [])
    }
    func searchDishes(householdID: UUID, query: String, limit: Int) async throws -> [MCPDishSearchResult] { [] }
}
