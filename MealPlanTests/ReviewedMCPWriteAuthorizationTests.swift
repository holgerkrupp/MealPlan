import Foundation
import XCTest
@testable import MealPlan

@MainActor
final class ReviewedMCPWriteAuthorizationTests: XCTestCase {
    private struct Executor: ReviewedMCPWriteExecutor {
        var calls = 0
        func execute(_ operation: ReviewedMCPWriteOperation, operationID: UUID) async throws -> ReviewedMCPWriteResult {
            .applied(operationID: operationID, detail: "ok")
        }
    }

    func testCannotExecuteBeforeApprovalAndExactPayloadIsRequired() async throws {
        let service = ReviewedMCPWriteAuthorization()
        let household = UUID()
        let credential = service.issueCredential(clientID: "client", householdID: household)
        let approval = try service.request(.setGroceryChecked(householdID: household, itemID: UUID(), checked: true), using: credential)
        do { _ = try await service.execute(approval, using: credential, executor: Executor()); XCTFail("unapproved write executed") }
        catch let error as ReviewedMCPWriteError { XCTAssertEqual(error, .notApproved) }
        do { try service.approve(approval, using: credential, payloadDigest: "forged") ; XCTFail("forged approval accepted") }
        catch let error as ReviewedMCPWriteError { XCTAssertEqual(error, .payloadMismatch) }
    }

    func testApprovalIsBoundToCredentialAndRevocation() async throws {
        let service = ReviewedMCPWriteAuthorization()
        let household = UUID(); let credential = service.issueCredential(clientID: "client", householdID: household)
        let approval = try service.request(.setGroceryChecked(householdID: household, itemID: UUID(), checked: false), using: credential)
        try service.approve(approval, using: credential, payloadDigest: approval.payloadDigest)
        service.revoke(credential)
        do { _ = try await service.execute(approval, using: credential, executor: Executor()); XCTFail("revoked credential executed") }
        catch let error as ReviewedMCPWriteError { XCTAssertEqual(error, .revokedCredential) }
    }

    func testApprovedRetryIsIdempotent() async throws {
        let service = ReviewedMCPWriteAuthorization(); let household = UUID()
        let credential = service.issueCredential(clientID: "client", householdID: household)
        let approval = try service.request(.setGroceryChecked(householdID: household, itemID: UUID(), checked: true), using: credential)
        try service.approve(approval, using: credential, payloadDigest: approval.payloadDigest)
        let first = try await service.execute(approval, using: credential, executor: Executor())
        let second = try await service.execute(approval, using: credential, executor: Executor())
        XCTAssertEqual(first, second)
    }
}
