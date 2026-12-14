//
//  ServerSettings.swift
//  URL normalisation for the self-hosted server address.
//

import Foundation

enum ServerSettings {
    static let placeholder = "http://192.168.1.20:3107"

    /// Accepts `host`, `host:port`, or a full URL and returns a usable http(s) URL.
    /// A bare host gets `http://` because self-hosted installs usually run plain
    /// HTTP on a LAN; public deployments should be entered with `https://`.
    static func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if !text.contains("://") {
            text = "http://" + text
        }

        guard var components = URLComponents(string: text) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let host = components.host, !host.isEmpty else { return nil }

        components.path = components.path.isEmpty ? "/" : components.path
        components.fragment = nil
        return components.url
    }

    static func display(_ raw: String) -> String {
        normalize(raw)?.absoluteString ?? raw
    }
}
