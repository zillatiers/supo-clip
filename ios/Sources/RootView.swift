//
//  RootView.swift
//  The app shell: setup screen until a server is configured, then the web client.
//

import SwiftUI

struct RootView: View {
    @Binding var serverURL: String
    @StateObject private var model = WebViewModel()
    @State private var showingSettings = false

    private var target: URL? { ServerSettings.normalize(serverURL) }

    var body: some View {
        NavigationStack {
            Group {
                if let target {
                    WebView(url: target, model: model)
                        .ignoresSafeArea(.container, edges: .bottom)
                } else {
                    SetupView(serverURL: $serverURL)
                }
            }
            .navigationTitle(target?.host ?? "SupoClip")
            .navigationBarTitleDisplayMode(.inline)
            .overlay(alignment: .top) {
                if model.isLoading, model.progress > 0, model.progress < 1 {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                }
            }
            .overlay(alignment: .bottom) {
                if let saved = model.savedFileName {
                    Text("Saved to \(saved)")
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .task(id: saved) {
                            try? await Task.sleep(nanoseconds: 3_500_000_000)
                            withAnimation { model.savedFileName = nil }
                        }
                }
            }
            .toolbar {
                if target != nil {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { model.goBack() } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .disabled(!model.canGoBack)
                        Spacer()
                        Button { model.goForward() } label: {
                            Image(systemName: "chevron.forward")
                        }
                        .disabled(!model.canGoForward)
                        Spacer()
                        Button { model.reload() } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        Spacer()
                        Button { showingSettings = true } label: {
                            Image(systemName: "gearshape")
                        }
                    }
                } else {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { showingSettings = true } label: {
                            Image(systemName: "gearshape")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(serverURL: $serverURL, model: model)
        }
    }
}

// MARK: - Setup

private struct SetupView: View {
    @Binding var serverURL: String
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connect your server")
                        .font(.largeTitle.bold())
                    Text("This app is a client for a SupoClip instance you run yourself. There is no subscription in self-host mode — the server you point at is the one that does the work.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Server address")
                        .font(.headline)
                    TextField(ServerSettings.placeholder, text: $draft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .padding(12)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    if let error {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Text("Use the address your phone can reach — the computer's LAN IP and port, for example http://192.168.1.20:3107. Public installs use https://.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    guard let url = ServerSettings.normalize(draft) else {
                        error = "That does not look like a server address."
                        return
                    }
                    error = nil
                    serverURL = url.absoluteString
                } label: {
                    Text("Connect")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer(minLength: 24)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Unofficial build")
                        .font(.footnote.weight(.semibold))
                    Text("Based on SupoClip. Not affiliated with or endorsed by Yves Computer Company LLC.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Link("Original repository", destination: URL(string: "https://github.com/FujiwaraChoki/supoclip")!)
                        .font(.caption)
                    Link("Official website", destination: URL(string: "https://www.supoclip.com/")!)
                        .font(.caption)
                }
            }
            .padding(24)
        }
        .onAppear { draft = serverURL }
    }
}
