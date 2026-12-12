import SwiftUI

/// The single starting point for creating a dish or importing a recipe.
/// This view only chooses a route; the existing import and review screens own
/// extraction and persistence.
@MainActor
struct AddRecipeEntryView: View {
    let onLink: (URL) -> Void
    let onSearch: () -> Void
    let onText: () -> Void
    let onScan: () -> Void
    let onManual: () -> Void
    let onFile: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingLink = false
    @State private var linkText = ""
    @State private var linkError = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button(String(localized: "Paste or enter a recipe link"), systemImage: "link") {
                        showingLink = true
                    }
                    Button(String(localized: "Search for a recipe"), systemImage: "magnifyingglass") {
                        finish(onSearch)
                    }
                } header: {
                    Text(String(localized: "Start with a recipe"))
                }

                Section {
                    Button(String(localized: "Paste recipe text"), systemImage: "doc.on.clipboard") {
                        finish(onText)
                    }
                    Button(String(localized: "Scan a recipe"), systemImage: "camera.viewfinder") {
                        finish(onScan)
                    }
                    Button(String(localized: "Import a recipe file"), systemImage: "square.and.arrow.down") {
                        finish(onFile)
                    }
                }

                Section {
                    Button(String(localized: "Create a dish manually"), systemImage: "plus.circle") {
                        finish(onManual)
                    }
                } footer: {
                    Text(String(localized: "A name is enough. You can add recipe details later."))
                }
            }
            .navigationTitle(String(localized: "Add recipe or dish"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .sheet(isPresented: $showingLink) {
                NavigationStack {
                    Form {
                        Section {
                            TextField(String(localized: "https://example.com/recipe"), text: $linkText)
#if os(iOS)
#if os(iOS)
                                .keyboardType(.URL)
#endif
                                .textInputAutocapitalization(.never)
#endif
                                .autocorrectionDisabled()
                            PasteButton(payloadType: String.self) { strings in
                                if let value = strings.first { linkText = value }
                            }
                        } footer: {
                            Text(String(localized: "MealPlan only reads the link after you choose Continue."))
                        }
                        if linkError {
                            Text(String(localized: "Enter a valid http or https link."))
                                .foregroundStyle(.red)
                        }
                    }
                    .navigationTitle(String(localized: "Recipe link"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "Cancel")) { showingLink = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Continue")) { continueWithLink() }
                                .buttonStyle(.glassProminent)
                        }
                    }
                }
            }
        }
    }

    private func finish(_ action: () -> Void) {
        dismiss()
        action()
    }

    private func continueWithLink() {
        let value = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host() != nil else {
            linkError = true
            return
        }
        showingLink = false
        dismiss()
        onLink(url)
    }
}

struct URLBox: Identifiable {
    let url: URL
    var id: URL { url }
}
