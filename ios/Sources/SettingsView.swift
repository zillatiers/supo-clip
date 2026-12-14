//
//  SettingsView.swift
//  Server address, site data, and the attribution the license requires.
//

import SwiftUI
import WebKit

struct SettingsView: View {
    @Binding var serverURL: String
    @ObservedObject var model: WebViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var confirmClear = false
    @State private var status: String?

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField(ServerSettings.placeholder, text: $draft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textContentType(.URL)
                    Button("Save address") {
                        guard let url = ServerSettings.normalize(draft) else {
                            status = "Enter a valid http(s) address."
                            return
                        }
                        serverURL = url.absoluteString
                        status = nil
                        dismiss()
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let status {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section("Site data") {
                    Button("Clear cookies and cache", role: .destructive) {
                        confirmClear = true
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: version)
                    Text("An unofficial client for a SupoClip server you run yourself. Self-hosted SupoClip has no subscription or paywall; billing only exists on the hosted service at supoclip.com.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Based on SupoClip. Not affiliated with or endorsed by Yves Computer Company LLC.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Link("Original repository", destination: URL(string: "https://github.com/FujiwaraChoki/supoclip")!)
                    Link("Official website", destination: URL(string: "https://www.supoclip.com/")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { draft = serverURL }
            .confirmationDialog(
                "Clear cookies and cache?",
                isPresented: $confirmClear,
                titleVisibility: .visible
            ) {
                Button("Clear everything", role: .destructive) {
                    model.clearWebsiteData {
                        status = nil
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You will be signed out of the server on this device.")
            }
        }
    }
}
