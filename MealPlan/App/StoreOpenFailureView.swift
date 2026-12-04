import SwiftUI
import SwiftData

/// Owns the app's durable container. When the store wouldn't open at launch
/// it holds an empty stand-in plus the reason, and `retry()` runs the same
/// non-destructive preflight and open again. Only a real, durable container
/// replaces the stand-in, so the interface (and its seeding and sync) is never
/// mounted on the stand-in.
@MainActor
@Observable
final class AppStoreStartup {
    private(set) var container: ModelContainer
    private(set) var openFailure: Error?
    private(set) var isRetrying = false

    init(container: ModelContainer, openFailure: Error?) {
        self.container = container
        self.openFailure = openFailure
    }

    func retry() async {
        guard openFailure != nil, !isRetrying else { return }
        isRetrying = true
        defer { isRetrying = false }
        // Let the progress indicator draw before the synchronous open.
        try? await Task.sleep(for: .milliseconds(50))
        let attempt = SharedStore.makeForApp()
        if attempt.openFailure == nil {
            container = attempt.container
        }
        openFailure = attempt.openFailure
    }
}

/// Shown instead of the app when the on-device store won't open. Nothing has
/// been changed at that point, and this screen doesn't change anything either.
struct StoreOpenFailureView: View {
    let startup: AppStoreStartup

    var body: some View {
        ContentUnavailableView {
            Label(String(localized: "MealPlan can’t open its data"), systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 12) {
                Text("MealPlan couldn’t open the recipes and plans stored on this device. Nothing was deleted. Make sure the device is unlocked and has free storage, then try again.")
                if let failure = startup.openFailure {
                    Text(failure.localizedDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        } actions: {
            Button {
                Task { await startup.retry() }
            } label: {
                if startup.isRetrying {
                    ProgressView()
                } else {
                    Text("Try Again")
                }
            }
            .buttonStyle(.glassProminent)
            .disabled(startup.isRetrying)
            .accessibilityLabel(Text("Try opening MealPlan’s data again"))

            if let failure = startup.openFailure {
                ShareLink(item: failure.localizedDescription) {
                    Label("Share Details", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.glass)
            }
        }
    }
}
