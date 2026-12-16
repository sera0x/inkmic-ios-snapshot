import SwiftUI

/// In-app settings (mirrors the iOS Settings bundle; both write the same
/// `inkmic.serverURL` preference). Deliberately has NO "clear data" action:
/// website data is persistent by design and never cleared by the shell.
struct SettingsView: View {
    @EnvironmentObject private var model: WebViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var serverURLText: String = AppConfig.serverURLString
    @State private var validationMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("Server URL", text: $serverURLText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .accessibilityIdentifier("inkmic.serverURLField")
                    if let validationMessage {
                        Text(validationMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button("Save and Reload") {
                        save()
                    }
                    .accessibilityIdentifier("inkmic.saveServerButton")
                    Text("Offline reading/downloads need the default server host (App-Bound Domains). A custom host works online only until it is added to the app in an update.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Reset to Default Server") {
                        AppConfig.setServerURLOverride(nil)
                        serverURLText = AppConfig.defaultServerURLString
                        validationMessage = nil
                        model.goHome()
                        dismiss()
                    }
                }

                Section("Page") {
                    Button("Home") {
                        model.goHome()
                        dismiss()
                    }
                    Button("Reload") {
                        model.reload()
                        dismiss()
                    }
                    Button("Back") {
                        model.goBack()
                        dismiss()
                    }
                    .disabled(!model.canGoBack)
                    Button("Forward") {
                        model.goForward()
                        dismiss()
                    }
                    .disabled(!model.canGoForward)
                    Button("Share This Page") {
                        dismiss()
                        // Let the sheet finish dismissing before presenting.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            model.shareCurrentPage()
                        }
                    }
                    .disabled(model.currentURL == nil)
                }

                Section("About") {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(AppConfig.appVersion)
                            .foregroundStyle(.secondary)
                    }
                    if let url = model.currentURL {
                        HStack {
                            Text("Current page")
                            Spacer()
                            Text(url.absoluteString)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            .navigationTitle("Inkmic Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("inkmic.settingsDoneButton")
                }
            }
        }
    }

    private func save() {
        guard AppConfig.validatedURL(from: serverURLText) != nil else {
            validationMessage = "Enter a valid http:// or https:// URL."
            return
        }
        validationMessage = nil
        AppConfig.setServerURLOverride(serverURLText)
        model.goHome()
        dismiss()
    }
}
