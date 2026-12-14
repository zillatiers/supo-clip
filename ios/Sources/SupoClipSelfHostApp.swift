//
//  SupoClipSelfHostApp.swift
//  Unofficial iOS client for a self-hosted SupoClip instance.
//

import SwiftUI

@main
struct SupoClipSelfHostApp: App {
    /// The base URL of the operator's own SupoClip server. Empty means "not configured yet".
    @AppStorage("server_url") private var serverURL: String = ""

    var body: some Scene {
        WindowGroup {
            RootView(serverURL: $serverURL)
        }
    }
}
