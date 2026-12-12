import CryptoKit
import Foundation
import SwiftData

enum ReviewedMCPWriteOperation: Codable, Equatable, Sendable {
    case planDish(householdID: UUID, dishID: UUID, date: Date, mealKey: String, servings: Int?)
    case addGroceryItems(householdID: UUID, listID: UUID, items: [String])
    case setGroceryChecked(householdID: UUID, itemID: UUID, checked: Bool)

    var householdID: UUID {
        switch self { case let .planDish(id, _, _, _, _), let .addGroceryItems(id, _, _), let .setGroceryChecked(id, _, _): id }
    }
    var idempotencyKey: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct ReviewedMCPWriteCredential: Sendable, Equatable {
    let token: UUID; let clientID: String; let householdID: UUID; let expiresAt: Date
}
struct ReviewedMCPWriteApproval: Sendable, Equatable {
    let operationID: UUID; let clientID: String; let householdID: UUID
    let operation: ReviewedMCPWriteOperation; let payloadDigest: String; let expiresAt: Date
}
enum ReviewedMCPWriteResult: Sendable, Equatable {
    case applied(operationID: UUID, detail: String)
    case alreadyApplied(operationID: UUID)
}
enum ReviewedMCPWriteError: Error, Equatable {
    case invalidCredential, expiredCredential, revokedCredential, householdMismatch
    case unknownApproval, expiredApproval, payloadMismatch, notApproved, unauthorized
    case invalidInput, persistenceFailed
}

/// Ephemeral, app-owned approval state. It is intentionally not SwiftData or CloudKit data.
@MainActor
final class ReviewedMCPWriteAuthorization {
    private struct CredentialState { var credential: ReviewedMCPWriteCredential; var revoked = false }
    private struct Pending { var approval: ReviewedMCPWriteApproval; var approved = false }
    private var credentials: [UUID: CredentialState] = [:]
    private var pending: [UUID: Pending] = [:]
    private var completed: [String: ReviewedMCPWriteResult] = [:]
    private let lifetime: TimeInterval

    init(lifetime: TimeInterval = 10 * 60) { self.lifetime = lifetime }
    func issueCredential(clientID: String, householdID: UUID, now: Date = .now) -> ReviewedMCPWriteCredential {
        let value = ReviewedMCPWriteCredential(token: UUID(), clientID: clientID, householdID: householdID, expiresAt: now.addingTimeInterval(lifetime))
        credentials[value.token] = CredentialState(credential: value); return value
    }
    func revoke(_ credential: ReviewedMCPWriteCredential) { credentials[credential.token]?.revoked = true }
    func request(_ operation: ReviewedMCPWriteOperation, using credential: ReviewedMCPWriteCredential, now: Date = .now) throws -> ReviewedMCPWriteApproval {
        try validate(credential, householdID: operation.householdID, now: now)
        let approval = ReviewedMCPWriteApproval(operationID: UUID(), clientID: credential.clientID, householdID: operation.householdID, operation: operation, payloadDigest: operation.idempotencyKey, expiresAt: min(credential.expiresAt, now.addingTimeInterval(lifetime)))
        pending[approval.operationID] = Pending(approval: approval); return approval
    }
    func approve(_ approval: ReviewedMCPWriteApproval, using credential: ReviewedMCPWriteCredential, payloadDigest: String, now: Date = .now) throws {
        try validate(credential, householdID: approval.householdID, now: now)
        guard let stored = pending[approval.operationID] else { throw ReviewedMCPWriteError.unknownApproval }
        guard stored.approval.payloadDigest == payloadDigest, payloadDigest == approval.payloadDigest else { throw ReviewedMCPWriteError.payloadMismatch }
        guard approval.expiresAt > now else { throw ReviewedMCPWriteError.expiredApproval }
        pending[approval.operationID]?.approved = true
    }
    func reject(_ approval: ReviewedMCPWriteApproval) { pending.removeValue(forKey: approval.operationID) }
    func execute(_ approval: ReviewedMCPWriteApproval, using credential: ReviewedMCPWriteCredential, now: Date = .now, executor: any ReviewedMCPWriteExecutor) async throws -> ReviewedMCPWriteResult {
        try validate(credential, householdID: approval.householdID, now: now)
        if let result = completed[approval.operation.idempotencyKey] { return result }
        guard let stored = pending[approval.operationID], stored.approval.payloadDigest == approval.payloadDigest else { throw ReviewedMCPWriteError.unknownApproval }
        guard approval.expiresAt > now else { throw ReviewedMCPWriteError.expiredApproval }
        guard stored.approved else { throw ReviewedMCPWriteError.notApproved }
        let result = try await executor.execute(approval.operation, operationID: approval.operationID)
        completed[approval.operation.idempotencyKey] = result; pending.removeValue(forKey: approval.operationID); return result
    }
    private func validate(_ credential: ReviewedMCPWriteCredential, householdID: UUID, now: Date) throws {
        guard credential.householdID == householdID else { throw ReviewedMCPWriteError.householdMismatch }
        guard credential.expiresAt > now else { throw ReviewedMCPWriteError.expiredCredential }
        guard let state = credentials[credential.token], state.credential == credential else { throw ReviewedMCPWriteError.invalidCredential }
        guard !state.revoked else { throw ReviewedMCPWriteError.revokedCredential }
    }
}

@MainActor
protocol ReviewedMCPWriteExecutor {
    func execute(_ operation: ReviewedMCPWriteOperation, operationID: UUID) async throws -> ReviewedMCPWriteResult
}
