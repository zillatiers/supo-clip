//
//  GetMoreRamApp.swift
//  GetMoreRam
//
//  Created by s s on 2025/3/14.
//

import SwiftUI

@main
struct GetMoreRamApp: App {
    init() {
        AnisetteDataHelper.registerDefaultPreferences()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
