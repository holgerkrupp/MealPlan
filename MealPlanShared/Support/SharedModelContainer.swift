import Foundation
import SwiftData
import OSLog
#if canImport(WidgetKit)
import WidgetKit
#endif

/// The one SwiftData store, shared between the app, the Share Extension and
/// the widgets through an App Group container. Every process opens the same
/// local store; the main app transports its records with CKSyncEngine.
enum SharedStore {

    static let appGroupID = "group.de.holgerkrupp.mealplan"
    static let cloudKitContainerID = "iCloud.de.holgerkrupp.mealplan"

    static let logger = Logger(subsystem: "de.holgerkrupp.mealplan", category: "persistence")

    static var models: [any PersistentModel.Type] {
        [
            Household.self,
            HouseholdMember.self,
            MealType.self,
            Dish.self,
            DishImage.self,
            Ingredient.self,
            IngredientAlias.self,
            IngredientPackageSize.self,
            IngredientMatchRule.self,
            DishIngredient.self,
            MealPlanEntry.self,
            MealRoutine.self,
            CookedLog.self,
            ShoppingList.self,
            ShoppingListItem.self,
            WeekTemplate.self,
            WeekTemplateEntry.self,
            MealMenu.self,
            MealMenuEntry.self,
            RecipeFeed.self,
            RecipeFeedItem.self,
            RecipeBookmark.self,
        ]
    }

    static func makeSchema() -> Schema { Schema(models) }

    /// URL of the shared SQLite store inside the App Group container. Falls
    /// back to the app's own Application Support directory if the group isn't
    /// available (e.g. entitlement not yet provisioned).
    ///
    /// Resolved once per process so the preflight, a retry and SwiftData all
    /// address the same file even if the group lookup were to change later.
    static let storeURL: URL = {
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return group.appending(path: "MealPlan.sqlite")
        }
        logger.fault("App Group container unavailable; using the app's own Application Support store")
        let support = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appending(path: "MealPlan.sqlite")
    }()

    /// Build the container. `cloudKit` is true only for the main app.
    /// Safe to call from any thread — no `mainContext` access here.
    static func container(cloudKit: Bool, inMemory: Bool = false) -> ModelContainer {
        // Must happen before the store is opened: it replaces the shared
        // transformer Core Data uses for every `[String]` attribute.
        LenientSecureUnarchiveTransformer.register()

        let schema = makeSchema()

        if inMemory {
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            return try! ModelContainer(for: schema, configurations: [config])
        }

        // SwiftData force-casts non-optional UUID properties while it
        // materializes rows. Repair legacy NULL UUIDs before opening the store,
        // otherwise backup and restore can crash before their error handling
        // gets a chance to run.
        let repair = StoreUUIDRepair.repairMissingUUIDs(at: storeURL, logger: logger)
        guard mayOpenStore(after: repair) else {
            fatalError("Could not safely prepare the MealPlan store before opening SwiftData: \(repair)")
        }

        // CKSyncEngine is the only CloudKit writer. Keeping SwiftData's
        // private mirror enabled here would create a second conflict path for
        // the same models and cannot address the shared database.
        let local = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        do {
            return try ModelContainer(for: schema, configurations: [local])
        } catch {
            fatalError("Could not open the MealPlan store: \(error)")
        }
    }

    /// The main app's store, or an empty stand-in plus the reason if it won't
    /// open, so the app can say so rather than crash at launch every time. The
    /// file is left exactly as it is: an update may be able to read it.
    @MainActor
    static func makeForApp(
        backgroundExecution: StoreOpenExecutionLease? = nil,
        isBackgroundLaunch: Bool = false
    ) -> (container: ModelContainer, openFailure: Error?) {
        LenientSecureUnarchiveTransformer.register()
        let schema = makeSchema()

        // Keep finite UIKit background time across the complete repair +
        // SwiftData open sequence. The app target owns the platform API; this
        // shared source is also compiled into extensions that cannot access
        // UIApplication.shared.
        if isBackgroundLaunch, backgroundExecution == nil {
            let failure = StoreStartupDeferredError(
                repair: .failed(stage: "backgroundTask.begin", code: 0),
                reason: "MealPlan could not reserve background time to safely open the data store. It has not been changed; try again when the app is active."
            )
            return (make(cloudKit: false, inMemory: true), failure)
        }
        defer { backgroundExecution?.end() }

        let repair = StoreUUIDRepair.repairMissingUUIDs(at: storeURL, logger: logger)
        guard repair == .healthy || repair == .storeMissing || isRepair(repair) else {
            let failure = StoreStartupDeferredError(repair: repair)
            logger.error("Store startup deferred after UUID preflight: \(failure.localizedDescription, privacy: .public)")
            return (make(cloudKit: false, inMemory: true), failure)
        }
        if backgroundExecution?.hasExpired() == true {
            let failure = StoreStartupDeferredError(repair: repair, reason: "Background execution time expired before opening SwiftData.")
            logger.warning("Store startup deferred because background execution time expired")
            return (make(cloudKit: false, inMemory: true), failure)
        }

        let local = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        do {
            let container = try ModelContainer(for: schema, configurations: [local])
            container.mainContext.undoManager = UndoManager()
            container.mainContext.undoManager?.levelsOfUndo = 20
            return (container, nil)
        } catch {
            logger.fault("Could not open the MealPlan store: \(error, privacy: .public)")
            return (make(cloudKit: false, inMemory: true), error)
        }
    }

    private static func isRepair(_ outcome: StoreUUIDRepair.Outcome) -> Bool {
        if case .repaired = outcome { return true }
        return false
    }

    private static func mayOpenStore(after outcome: StoreUUIDRepair.Outcome) -> Bool {
        outcome == .healthy || outcome == .storeMissing || isRepair(outcome)
    }

    /// Open the shared store without CloudKit and without trapping. The
    /// widgets use this: a timeline provider that crashes takes the whole
    /// widget down on every refresh, where an empty view merely looks empty.
    static func containerIfAvailable() -> ModelContainer? {
        #if os(macOS) && !targetEnvironment(macCatalyst)
        return openWidgetStoreIfAvailable(shouldDefer: { false })
        #else
        let attempt = WidgetStoreOpenAttempt()
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Open MealPlan widget store") { expired in
            if expired {
                attempt.expire()
            } else {
                attempt.start {
                    guard !attempt.hasExpired else { return nil }
                    return openWidgetStoreIfAvailable(shouldDefer: { attempt.hasExpired })
                }
            }
        }
        return attempt.waitForResult()
        #endif
    }

    private static func openWidgetStoreIfAvailable(shouldDefer: () -> Bool) -> ModelContainer? {
        LenientSecureUnarchiveTransformer.register()
        let schema = makeSchema()
        let repair = StoreUUIDRepair.repairMissingUUIDs(at: storeURL, logger: logger)
        // The app owns creating the store. A widget that is refreshed before
        // the app's first launch shows its empty state instead of letting
        // SwiftData create the file from a short-lived extension process.
        guard repair != .storeMissing else { return nil }
        guard mayOpenStore(after: repair) else {
            logger.warning("Widget store open deferred after UUID repair result: \(String(describing: repair), privacy: .public)")
            return nil
        }
        // WidgetKit can expire an extension while the synchronous SQLite
        // preflight is running. Do not cross into SwiftData's non-cancellable
        // store open after the execution assertion has expired.
        guard !shouldDefer() else {
            logger.debug("Widget store open deferred after background activity expired")
            return nil
        }
        let local = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        do {
            return try ModelContainer(for: schema, configurations: [local])
        } catch {
            logger.error("Could not open the MealPlan store: \(error.localizedDescription)")
            return nil
        }
    }

    /// Main-app entry point: container with an undo manager on the main context.
    @MainActor
    static func make(cloudKit: Bool, inMemory: Bool = false) -> ModelContainer {
        let c = container(cloudKit: cloudKit, inMemory: inMemory)
        // An in-memory container is used for transient import staging,
        // previews, and tests. Core Data can tear down its sole connection
        // while an undo snapshot still requests permanent IDs, producing
        // "No eligible connection available". Transient stores do not need
        // UI undo history; the durable app store still does.
        if !inMemory {
            c.mainContext.undoManager = UndoManager()
            c.mainContext.undoManager?.levelsOfUndo = 20
        }
        return c
    }

    /// Ask the system to refresh all widget timelines. No-op where WidgetKit
    /// isn't available (macOS build without the widget target loaded, etc.).
    /// The timeline reload and synchronous notification observers are deferred
    /// and coalesced so a committed edit does not hold up its interaction.
    static func reloadWidgets() {
        Task { @MainActor in
            await WidgetRefreshScheduler.schedule()
        }
    }
}

/// Bridges Foundation's asynchronous app-extension execution assertion to
/// the synchronous WidgetKit store loader. The operation starts once; if the
/// assertion expires before it starts, the widget gets a safe empty snapshot.
private final class WidgetStoreOpenAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    private var started = false
    private var completed = false
    private var expired = false
    private var container: ModelContainer?

    var hasExpired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return expired
    }

    func start(_ operation: @Sendable () -> ModelContainer?) {
        lock.lock()
        guard !started, !completed else {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()

        let opened = operation()

        lock.lock()
        if !expired { container = opened }
        completed = true
        lock.unlock()
        finished.signal()
    }

    func expire() {
        lock.lock()
        expired = true
        let shouldFinish = !started && !completed
        if shouldFinish { completed = true }
        lock.unlock()
        if shouldFinish { finished.signal() }
    }

    func waitForResult() -> ModelContainer? {
        finished.wait()
        lock.lock()
        defer { lock.unlock() }
        return container
    }
}

/// Explains why the durable store was left unopened. The app can retry the
/// same non-destructive preflight on its next launch after the competing
/// process or background execution window has ended.
private struct StoreStartupDeferredError: LocalizedError {
    let repair: StoreUUIDRepair.Outcome
    var reason: String?

    init(repair: StoreUUIDRepair.Outcome, reason: String? = nil) {
        self.repair = repair
        self.reason = reason
    }

    var errorDescription: String? {
        if let reason { return reason }
        switch repair {
        case .contended(let stage, let code):
            return "The data store is busy during startup (\(stage), SQLite \(code)). It has not been changed; opening can be retried."
        case .failed(let stage, let code):
            return "The data store could not complete startup preparation (\(stage), SQLite \(code)). It has not been changed."
        case .storeMissing, .healthy, .repaired:
            return "The data store could not complete startup preparation. It has not been changed."
        }
    }
}

/// Platform-neutral handle for finite background execution time held by the
/// app target around a startup store repair/open attempt.
@MainActor
struct StoreOpenExecutionLease {
    let hasExpired: @MainActor () -> Bool
    let end: @MainActor () -> Void
}

@MainActor
private enum WidgetRefreshScheduler {
    private static var scheduledTask: Task<Void, Never>?

    static func schedule() async {
        guard scheduledTask == nil else { return }
        scheduledTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
            NotificationCenter.default.post(name: .mealPlanDataDidChange, object: nil)
            scheduledTask = nil
        }
    }
}

/// Remote reconciliation, maintenance, and derived-list rebuilds are not
/// user edits. Disabling registration for the complete mutation/save avoids
/// SwiftData trying to snapshot deleted objects for the UI undo manager.
@MainActor
func withoutUndoRegistration<T>(in context: ModelContext, _ operation: () throws -> T) rethrows -> T {
    let previous = context.undoManager
    context.undoManager = nil
    defer { context.undoManager = previous }
    return try operation()
}

/// A remote or maintenance write must restore its model graph without letting
/// SwiftData's UI UndoManager snapshot deleted or modified objects. Keep the
/// rollback inside the disabled-registration scope as well as the save.
@MainActor
func nonUndoableStoreTransaction<T>(in context: ModelContext, _ operation: () throws -> T) throws -> T {
    try withoutUndoRegistration(in: context) {
        do {
            return try operation()
        } catch {
            context.rollback()
            throw error
        }
    }
}

extension Notification.Name {
    /// Posted after app data that can appear in widgets, Spotlight, or Siri
    /// changes. The main app debounces it before refreshing its semantic index.
    static let mealPlanDataDidChange = Notification.Name("de.holgerkrupp.mealplan.dataDidChange")
}
