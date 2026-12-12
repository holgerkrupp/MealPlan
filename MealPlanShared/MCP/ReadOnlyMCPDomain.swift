import Foundation

/// The data scopes that may be granted to a local MCP client.
enum MCPReadScope: String, Codable, Hashable, Sendable {
    case mealPlan
    case groceryLists
    case dishSearch
}

struct MCPReadAuthorization: Equatable, Sendable {
    let householdID: UUID
    let scopes: Set<MCPReadScope>
    let isActiveMember: Bool
    let isAccountCurrent: Bool

    func permits(_ scope: MCPReadScope) -> Bool {
        isActiveMember && isAccountCurrent && scopes.contains(scope)
    }
}

/// App-owned projection of the current account and selected household.
/// Implementations must return nil when the account/session is unavailable.
protocol MCPReadAuthorizationProvider: Sendable {
    func currentMCPReadAuthorization() async -> MCPReadAuthorization?
}

struct MCPMealPlanRequest: Equatable, Sendable {
    let startDate: Date
    let endDate: Date

    init(startDate: Date, endDate: Date) {
        self.startDate = startDate.startOfDay
        self.endDate = endDate.startOfDay
    }
}

struct MCPMealPlan: Codable, Equatable, Sendable {
    let householdID: UUID
    let startDate: Date
    let endDate: Date
    let days: [MCPMealPlanDay]
}

struct MCPMealPlanDay: Codable, Equatable, Sendable {
    let date: Date
    let meals: [MCPMeal]
}

struct MCPMeal: Codable, Equatable, Sendable {
    let id: UUID
    let mealSlot: String
    let title: String
    let dishID: UUID?
    let servings: Int?
    let skipped: Bool
    let isEatingOut: Bool
}

struct MCPGroceryListSummary: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let isGenerated: Bool
}

struct MCPGroceryList: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let isGenerated: Bool
    let rangeStart: Date?
    let rangeEnd: Date?
    let items: [MCPGroceryItem]
}

struct MCPGroceryItem: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let amount: String?
    let unit: String?
    let isChecked: Bool
    let isManual: Bool
    let category: String
    let sourceDishNames: [String]
}

struct MCPDishSearchResult: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
}

enum MCPReadError: Error, Equatable, Sendable {
    case unauthorized
    case scopeNotEnabled
    case invalidDateRange
    case dateRangeTooLarge
    case invalidQuery
    case invalidIdentifier
    case payloadTooLarge
    case notFound
}

/// This is deliberately a value-only boundary. Implementations may use
/// SwiftData or an existing service internally, but no model object crosses it.
protocol MCPReadOnlyDataSource: Sendable {
    func mealPlan(householdID: UUID, request: MCPMealPlanRequest) async throws -> MCPMealPlan
    func groceryLists(householdID: UUID) async throws -> [MCPGroceryListSummary]
    func groceryList(householdID: UUID, listID: UUID, uncheckedOnly: Bool) async throws -> MCPGroceryList
    func searchDishes(householdID: UUID, query: String, limit: Int) async throws -> [MCPDishSearchResult]
}

/// Domain/tool layer for the read-only MCP allowlist. Transport code must pass
/// the authorization projection obtained from the current household session;
/// this layer never selects a household or falls back to the first record.
struct MCPReadOnlyTools: Sendable {
    static let maximumMealPlanDays = 31
    static let maximumSearchResults = 25
    static let maximumQueryLength = 200

    private let authorization: MCPReadAuthorization
    private let dataSource: any MCPReadOnlyDataSource

    init(authorization: MCPReadAuthorization, dataSource: any MCPReadOnlyDataSource) {
        self.authorization = authorization
        self.dataSource = dataSource
    }

    func getMealPlan(startDate: Date, endDate: Date) async throws -> MCPMealPlan {
        try require(.mealPlan)
        let request = MCPMealPlanRequest(startDate: startDate, endDate: endDate)
        guard request.endDate >= request.startDate else { throw MCPReadError.invalidDateRange }
        let days = Calendar.current.dateComponents([.day], from: request.startDate, to: request.endDate).day ?? 0
        guard days < Self.maximumMealPlanDays else { throw MCPReadError.dateRangeTooLarge }
        return try await dataSource.mealPlan(householdID: authorization.householdID, request: request)
    }

    func listGroceryLists() async throws -> [MCPGroceryListSummary] {
        try require(.groceryLists)
        return try await dataSource.groceryLists(householdID: authorization.householdID)
    }

    func getGroceryList(listID: UUID, uncheckedOnly: Bool = false) async throws -> MCPGroceryList {
        try require(.groceryLists)
        guard listID != UUID() else { throw MCPReadError.invalidIdentifier }
        let list = try await dataSource.groceryList(householdID: authorization.householdID, listID: listID, uncheckedOnly: uncheckedOnly)
        guard list.items.count <= 2_000 else { throw MCPReadError.payloadTooLarge }
        return list
    }

    func searchDishes(query: String, limit: Int = 10) async throws -> [MCPDishSearchResult] {
        try require(.dishSearch)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maximumQueryLength else { throw MCPReadError.invalidQuery }
        return try await dataSource.searchDishes(
            householdID: authorization.householdID,
            query: trimmed,
            limit: min(max(limit, 1), Self.maximumSearchResults)
        )
    }

    private func require(_ scope: MCPReadScope) throws {
        guard authorization.isActiveMember, authorization.isAccountCurrent else { throw MCPReadError.unauthorized }
        guard authorization.scopes.contains(scope) else { throw MCPReadError.scopeNotEnabled }
    }
}
