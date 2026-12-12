import SwiftUI
import SwiftData
import CloudKit
import OSLog
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@main
struct MealPlanApp: App {
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Owns the durable container. When the store wouldn't open, `container`
    /// is an empty stand-in and the real interface must stay away from it:
    /// seeding or syncing there would read as everything having been deleted.
    /// A successful retry swaps in the durable container.
    @State private var storeStartup: AppStoreStartup
    private var container: ModelContainer { storeStartup.container }
    private var storeOpenFailure: Error? { storeStartup.openFailure }
    @State private var appState = AppState()
    @State private var purchaseManager = PurchaseManager.shared
    @State private var reviewCoordinator = AppReviewPromptCoordinator()
    /// Calendar integration. Creating it touches no calendar data and never
    /// asks for permission — it only reads the (off by default) preference.
    @State private var calendarStore = CalendarContextStore()
    /// Where (if anywhere) the plan is published into a calendar. Created
    /// eagerly like the other stores above; it only acts once a destination
    /// has actually been chosen in Settings.
    @State private var publishedCalendarSettings = PublishedCalendarSettings()
    /// Writes the plan into that calendar via EventKit. A single shared
    /// instance so the whole app talks to the same `EKEventStore`.
    @State private var calendarEventWriter: any CalendarEventWriting = EventKitCalendarWriter()

    @Environment(\.scenePhase) private var scenePhase

    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    init() {
        // Unit tests run inside the app process. Opening the production store
        // and starting its sync services there races the transient SwiftData
        // containers owned by persistence tests, and Core Data can terminate
        // those tests with "No eligible connection available".
        let container: ModelContainer
        let storeOpenFailure: Error?
        if Self.isRunningTests {
            container = SharedStore.make(cloudKit: false, inMemory: true)
            storeOpenFailure = nil
        } else {
            #if canImport(UIKit)
            let isBackgroundLaunch = UIApplication.shared.applicationState == .background
            let execution = StartupStoreExecution.begin()
            let lease = execution.map { execution in
                StoreOpenExecutionLease(
                    hasExpired: { execution.hasExpired },
                    end: { execution.end() }
                )
            }
            (container, storeOpenFailure) = SharedStore.makeForApp(
                backgroundExecution: lease,
                isBackgroundLaunch: isBackgroundLaunch
            )
            #else
            (container, storeOpenFailure) = SharedStore.makeForApp()
            #endif
        }
        _storeStartup = State(initialValue: AppStoreStartup(container: container, openFailure: storeOpenFailure))
        // Before the first view asks a tip whether it may show.
        MealPlanTips.configure()
    }

    var body: some Scene {
        // Giving the main scene a stable identifier lets the Window menu
        // restore it after its last window has been closed on macOS.
        WindowGroup(id: "main") {
            // The awning comes down over the real interface, which is mounted
            // and doing its launch work underneath the whole time.
            if storeOpenFailure != nil {
                StoreOpenFailureView(startup: storeStartup)
            } else {
            AppLaunchContainerView {
                AppReviewPromptHost(
                    coordinator: reviewCoordinator,
                    isBusy: {
                        appState.isLookingForCloudHousehold
                            || appState.cloudBootstrapState.isWorking
                            || appState.pendingAddDish != nil
                            || appState.importNotice != nil
                            || appState.cookingSession.hasInterruptedSession
                            || purchaseManager.purchaseInFlight
                            || !UserDefaults.standard.bool(forKey: OnboardingPreferenceKeys.didCompleteOnboarding)
                    }
                ) {
                    RootView()
                        .environment(appState)
                        .environment(calendarStore)
                        .environment(purchaseManager)
                        .environment(publishedCalendarSettings)
                        .environment(\.calendarEventWriter, calendarEventWriter)
                }
                    .task {
                        guard !Self.isRunningTests else { return }
                        // Open the on-device store synchronously. This creates
                        // a usable first-run household too, rather than
                        // leaving a new install on a cloud-loading screen.
                        appState.bootstrap(
                            context: container.mainContext,
                            planningThrough: purchaseManager.latestPlanningDate()
                        )
                        // Share extensions cannot launch this process. Once
                        // the store is usable, install (but do not consume) a
                        // queued destination; RootView acknowledges it after
                        // accepting the actual route.
                        appState.markReadyForShareHandoff()

                        // CloudKit is a reconciliation step, never a launch
                        // prerequisite. Keep it separate from the foreground
                        // setup so a slow account lookup cannot hold the app
                        // (or its local data) hostage.
                        Task { @MainActor in
                            await appState.bootstrapFromCloud(
                                context: container.mainContext,
                                planningThrough: purchaseManager.latestPlanningDate()
                            )
                        }

                        await purchaseManager.prepareForLaunch()
                        MealPlanSpotlightIndexer.scheduleReindex(context: container.mainContext)
                        await MealNotificationScheduler.shared.refreshFromStore(context: container.mainContext)
                        await calendarStore.start()
                        #if os(macOS)
                        if MCPServer.shared.hasCredential {
                            try? MCPServer.shared.start()
                        }
                        #endif
                        #if os(iOS)
                        // The watch shows a flattened copy of the plan and the
                        // shopping list; from here on every save is pushed to
                        // it. Nothing depends on the link working.
                        PhoneWatchSyncService.shared.start(context: container.mainContext) {
                            appState.shoppingRange.localizedName
                        }
                        #endif
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .mealPlanDataDidChange)) { _ in
                        guard !Self.isRunningTests else { return }
                        MealPlanSpotlightIndexer.scheduleReindex(context: container.mainContext)
                        PublishedCalendarService.scheduleRefreshIfNeeded(
                            household: appState.currentHousehold,
                            settings: publishedCalendarSettings,
                            context: container.mainContext,
                            writer: calendarEventWriter
                        )
                    }
                    .onChange(of: scenePhase) { _, phase in
                        #if os(macOS)
                        if phase == .background { MCPServer.shared.stop() }
                        if phase == .active, MCPServer.shared.hasCredential { try? MCPServer.shared.start() }
                        #endif
                        #if os(iOS)
                        HouseholdRecordSyncService.shared.setForegroundWorkAdmission(phase == .active)
                        #endif
                        // Calendar access can be revoked while the app is away.
                        guard phase == .active, !Self.isRunningTests else { return }
                        // A notification or AlarmKit request may have been
                        // removed or denied while the app was suspended. Keep
                        // platform scheduling reconciled with the persisted
                        // canonical timer state on every foreground return.
                        appState.cookingSession.reconcileTimers()
                        appState.acceptPendingShareHandoff()
                        MealPlanSpotlightIndexer.scheduleReindex(context: container.mainContext)
                        Task {
                            await calendarStore.applicationBecameActive()
                            if let household = appState.currentHousehold {
                                // The same coalesced refresh handles an
                                // extension-side App Group write, a push, or
                                // a role/removal change while we were away.
                                do {
                                    try await HouseholdCollaborationRefreshCoordinator.shared.refresh(
                                        household: household,
                                        context: container.mainContext,
                                        session: appState.collaboration
                                    )
                                } catch {
                                    HouseholdRecordSyncService.shared.recordBackgroundFailure(error)
                                }
                            }
                            if !appState.isGuest {
                                await RecipeFeedBackgroundRefresh.run(context: container.mainContext)
                            }
                        }
                        RecipeFeedBackgroundRefresh.scheduleNextRun()
                        PublishedCalendarService.scheduleRefreshIfNeeded(
                            household: appState.currentHousehold,
                            settings: publishedCalendarSettings,
                            context: container.mainContext,
                            writer: calendarEventWriter
                        )
                    }
                    .onChange(of: purchaseManager.isUnlocked) { wasUnlocked, isUnlocked in
                        guard isUnlocked, !wasUnlocked, let household = appState.currentHousehold else { return }
                        MealRoutineScheduler.apply(
                            for: household,
                            context: container.mainContext,
                            memberName: appState.currentMemberName
                        )
                    }
                    .onOpenURL { url in
                        appState.handle(openedURL: url, context: container.mainContext)
                    }
            }
            }
        }
        .modelContainer(container)
        #if os(iOS)
        // Feeds refresh while the app is away so the recipes are already there
        // — and already readable offline — next time it is opened. iOS decides
        // if and when this runs, so nothing depends on it.
        .backgroundTask(.appRefresh(RecipeFeedBackgroundRefresh.taskIdentifier)) {
            await RecipeFeedBackgroundRefresh.scheduleNextRun()
            // Never refresh into the empty stand-in.
            guard await storeOpenFailure == nil else { return }
            await RecipeFeedBackgroundRefresh.run(container: container)
        }
        #endif
        .commands { MealPlanCommands() }
        #if os(macOS)
        .defaultSize(width: 1180, height: 820)
        #endif

        #if os(macOS) || os(iOS) || os(visionOS)
        // Recipes, planning, subscribing and the rest of the auxiliary screens
        // open here rather than in a sheet over the main window — on Mac and
        // Vision Pro always, on iPad whenever the system offers more than one
        // scene. Elsewhere `detailPresentation` keeps its sheet and this group
        // simply never has a window in it.
        WindowGroup("MealPlan", for: DetailWindowRoute.self) { $route in
            if storeOpenFailure != nil {
                StoreOpenFailureView(startup: storeStartup)
            } else if let route {
                AppReviewPromptHost(
                    coordinator: reviewCoordinator,
                    isBusy: {
                        appState.isLookingForCloudHousehold
                            || appState.cloudBootstrapState.isWorking
                            || appState.pendingAddDish != nil
                            || appState.importNotice != nil
                            || appState.cookingSession.hasInterruptedSession
                            || purchaseManager.purchaseInFlight
                            || !UserDefaults.standard.bool(forKey: OnboardingPreferenceKeys.didCompleteOnboarding)
                    }
                ) {
                    DetailWindow(route: route)
                        .environment(appState)
                        .environment(calendarStore)
                        .environment(purchaseManager)
                        .environment(publishedCalendarSettings)
                        .environment(\.calendarEventWriter, calendarEventWriter)
                }
            }
        }
        .defaultSize(width: 760, height: 780)
        .modelContainer(container)
        // No `.commands` here on purpose: menus declared on a scene are
        // app-wide, and declaring the same set twice puts a second copy of
        // Plan / Dishes / Shopping list in the menu bar.
        #if os(macOS)
        // These windows are one screen each, not documents with a sidebar, so
        // the toolbar sits in the title bar rather than under it.
        .windowToolbarStyle(.unified)
        #endif
        #endif

        #if os(macOS)
        // Cooking is the only auxiliary screen that needs a wider initial
        // workspace. Keep that size scoped to its own scene so recipe and
        // planning windows retain their compact default.
        WindowGroup("Cooking", for: CookingWindowRoute.self) { $route in
            if storeOpenFailure != nil {
                StoreOpenFailureView(startup: storeStartup)
            } else if let route {
                DetailWindow(route: .cookRecipe(route.dishID))
                    .environment(appState)
            }
        }
        .defaultSize(width: 1050, height: 750)
        .modelContainer(container)
        .windowToolbarStyle(.unified)
        #endif

        #if os(visionOS)
        // Cooking uses small, independently placeable panels in the cook's
        // space. Every panel observes the same durable session on `AppState`,
        // so checking an ingredient or advancing a step updates all of them.
        WindowGroup("Cooking", for: SpatialCookingWindowRoute.self) { $route in
            if storeOpenFailure != nil {
                StoreOpenFailureView(startup: storeStartup)
            } else if let route {
                SpatialCookingWindow(route: route)
                    .environment(appState)
                    .environment(purchaseManager)
            }
        }
        .defaultSize(width: 560, height: 640)
        .modelContainer(container)
        #endif

        #if os(macOS)
        Settings {
            // SettingsView sizes its own window: it is a sidebar of panes, the
            // shape people expect from a macOS Settings window.
            if storeOpenFailure != nil {
                StoreOpenFailureView(startup: storeStartup)
            } else {
            SettingsView()
                .environment(appState)
                .environment(calendarStore)
                .environment(purchaseManager)
                .environment(publishedCalendarSettings)
                .environment(\.calendarEventWriter, calendarEventWriter)
                .modelContainer(container)
            }
        }
        // `SettingsView` gives itself the fixed size a System Settings window
        // has; without this the frame is a suggestion the window ignores.
        .windowResizability(.contentSize)
        #endif
    }
}

#if canImport(UIKit)
/// Finite UIKit background time for a cold background launch or a foreground
/// launch that transitions away while its shared store is opening.
@MainActor
private final class StartupStoreExecution {
    private let application: UIApplication
    private let identifier: UIBackgroundTaskIdentifier
    private let expiration = StartupStoreExpiration()

    private init?(application: UIApplication) {
        self.application = application
        let expiration = self.expiration
        let taskID = application.beginBackgroundTask(withName: "Open MealPlan store") {
            expiration.markExpired()
        }
        guard taskID != .invalid else { return nil }
        self.identifier = taskID
    }

    static func begin() -> StartupStoreExecution? {
        StartupStoreExecution(application: UIApplication.shared)
    }

    var hasExpired: Bool { expiration.hasExpired }

    func end() {
        application.endBackgroundTask(identifier)
    }
}

private final class StartupStoreExpiration: @unchecked Sendable {
    private let lock = NSLock()
    private var expired = false

    var hasExpired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return expired
    }

    func markExpired() {
        lock.lock()
        expired = true
        lock.unlock()
    }
}

/// Configures app and scene lifecycle hooks used by CloudKit sharing.
///
/// Scene-based iOS versions deliver invitations to `MealPlanSceneDelegate`
/// below. It only queues the invitation — actually accepting it needs the
/// `ModelContext` that exists once SwiftUI has built the view hierarchy.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.registerForRemoteNotifications()
        return true
    }

    /// CloudKit invitations are scene events in a scene-based app. SwiftUI
    /// doesn't install an app-owned scene delegate unless we explicitly
    /// provide one, so without this configuration iOS opens MealPlan after
    /// the system acceptance sheet but never delivers the share metadata.
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        Self.sceneConfiguration(for: connectingSceneSession.role)
    }

    static func sceneConfiguration(for role: UISceneSession.Role) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: nil,
            sessionRole: role
        )
        if role == .windowApplication {
            configuration.delegateClass = MealPlanSceneDelegate.self
        }
        return configuration
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let completion = BackgroundFetchCompletion(completionHandler)
        let backgroundFetchID = HouseholdRecordSyncService.shared.prepareRemoteFetch()
        let task = UIApplicationBackgroundTask(
            application: application,
            completion: completion,
            backgroundFetchID: backgroundFetchID
        )
        guard task.begin() else {
            completion.finish(.failed)
            return
        }

        Task { @MainActor in
            defer { task.end() }
            let outcome = await HouseholdRecordSyncService.shared.fetchChanges(
                shouldScanLocalChanges: false,
                backgroundFetchID: backgroundFetchID
            )
            switch outcome {
            case .newData:
                if HouseholdRecordSyncService.shared.hasActiveShare {
                    NotificationCenter.default.post(name: .mealPlanCollaborationRefreshRequested, object: nil)
                }
                completion.finish(.newData)
            case .noData:
                completion.finish(.noData)
            case .failed:
                completion.finish(.failed)
            }
        }
    }
}

/// The UIKit completion handler can be reached by both normal completion and
/// background-task expiration. Keep the exactly-once guarantee independent of
/// which callback wins.
private final class BackgroundFetchCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var hasFinished = false
    private let handler: (UIBackgroundFetchResult) -> Void

    init(_ handler: @escaping (UIBackgroundFetchResult) -> Void) {
        self.handler = handler
    }

    func finish(_ result: UIBackgroundFetchResult) {
        lock.lock()
        guard !hasFinished else { lock.unlock(); return }
        hasFinished = true
        lock.unlock()
        handler(result)
    }
}

@MainActor
private final class UIApplicationBackgroundTask {
    private let logger = Logger(subsystem: "de.holgerkrupp.mealplan", category: "background-task")
    private let application: UIApplication
    private let completion: BackgroundFetchCompletion
    private let backgroundFetchID: UUID
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var ended = false

    init(
        application: UIApplication,
        completion: BackgroundFetchCompletion,
        backgroundFetchID: UUID
    ) {
        self.application = application
        self.completion = completion
        self.backgroundFetchID = backgroundFetchID
    }

    func begin() -> Bool {
        identifier = application.beginBackgroundTask(withName: "MealPlan household sync") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                HouseholdRecordSyncService.shared.requestCancellationAtPersistenceBoundary(for: self.backgroundFetchID)
                self.logger.error("backgroundTask.expire")
                self.completion.finish(.failed)
                self.end()
            }
        }
        if identifier != .invalid { logger.info("backgroundTask.start") }
        return identifier != .invalid
    }

    func end() {
        guard !ended, identifier != .invalid else { return }
        ended = true
        application.endBackgroundTask(identifier)
        identifier = .invalid
        logger.info("backgroundTask.end")
    }
}

/// Receives CloudKit invitations for SwiftUI's scene-based lifecycle.
///
/// UIKit uses two different paths: an already-connected window receives
/// `windowScene(_:userDidAcceptCloudKitShareWith:)`, while an invitation that
/// launches the app arrives in the new scene's connection options. Funnel
/// both through the in-memory inbox so `RootView` can accept them once its
/// SwiftData context is ready.
final class MealPlanSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            HouseholdShareInvitationInbox.shared.enqueue(metadata)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata
    ) {
        HouseholdShareInvitationInbox.shared.enqueue(cloudKitShareMetadata)
    }
}
#elseif os(macOS)
/// macOS equivalent of the iOS `AppDelegate` hook above.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.registerForRemoteNotifications()
    }

    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        HouseholdShareInvitationInbox.shared.enqueue(cloudKitShareMetadata)
    }


    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Task {
            let outcome = await HouseholdRecordSyncService.shared.fetchChanges(shouldScanLocalChanges: false)
            if case .newData = outcome, HouseholdRecordSyncService.shared.hasActiveShare {
                NotificationCenter.default.post(name: .mealPlanCollaborationRefreshRequested, object: nil)
            }
        }
    }
}
#endif
