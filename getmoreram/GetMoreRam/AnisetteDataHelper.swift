//
//  FetchAnisetteDataOperation.swift
//  AltStore
//
//  Created by Riley Testut on 1/7/20.
//  Copyright © 2020 Riley Testut. All rights reserved.
//
//  Modified build: auto-checking Anisette server list, Client-Info repair,
//  UTC timestamps, request retries and server failover.
//

import Foundation
import CryptoKit
import StosSign_API
import StosSign_Auth
import StosSign_Common

final class AnisetteDataHelper
{
    struct ServerProbe: Sendable {
        let address: String
        let url: URL?
        let healthy: Bool
        let detail: String
    }

    var socket: URLSessionWebSocketTask?
    
    var url: URL?
    var startProvisioningURL: URL?
    var endProvisioningURL: URL?
    
    var clientInfo: String?
    var userAgent: String?
    
    var mdLu: String?
    var deviceId: String?
    
    var menuAnisetteURL: String?
    
    static var shared: AnisetteDataHelper = AnisetteDataHelper()
    
    var loggingFunc: ((String)->Void)?
    
    // MARK: - DEFAULTS
    
    /// Current Mac identity with "Mac OS X;" casing. Apple's GSA edge answers
    /// 503 when the Client-Info carries lowercase "macOS;" (what the public
    /// jkcoxson v3 servers advertise), and GsService2 answers -22410 when the
    /// Xcode bundle headers travel with the older 27.0 identity.
    static let defaultClientInfoOverride = "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    
    /// Default shipped by the previous build; replaced once by the migration.
    static let legacyClientInfoOverride = "<Mac15,7> <Mac OS X;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    
    /// Built-in server list. The two jkcoxson hosts are first because they are
    /// the only public v3 servers that complete provisioning reliably; the
    /// rest of the official SideStore list follows as fallbacks.
    static let defaultServerList: [String] = [
        "https://ani.jkcoxson.com",
        "https://mac-ani.jkcoxson.com",
        "https://ani.sidestore.io",
        "https://ani.sidestore.app",
        "https://ani.sidestore.zip",
        "https://ani.846969.xyz",
        "https://new.ani.sidestore.io",
        "https://win.ani.sidestore.io",
        "https://ani.npeg.us",
        "http://5.249.163.88:6969",
        "https://anisette.wedotstud.io",
        "https://ani.xu30.top",
        "https://ani.owoellen.rocks",
        "https://ani.idevicehacked.com",
        "https://ani.neoarz.com",
        "https://ani3server.fly.dev",
        "https://ani.jaydenha.uk",
        "https://anisette.crystall1ne.dev",
        "https://omni.ethxn.xyz",
        "https://ani.sjwon0368.dpdns.org",
        "https://ani.uwucloud.fun",
        "https://anisette.lillq.me"
    ]
    
    static let defaultServerListText: String = defaultServerList.joined(separator: "\n")
    
    /// Registered defaults only fill keys the user has never stored, so an
    /// existing install keeps its saved values (malformed ones are repaired on
    /// use in fetchClientInfo).
    static func registerDefaultPreferences() {
        UserDefaults.standard.register(defaults: [
            "AnisetteAutoSelect": true,
            "AnisetteServerList": defaultServerListText,
            "AnisetteUseCustomClientInfo": true,
            "AnisetteCustomClientInfo": defaultClientInfoOverride
        ])
        migrateClientIdentityIfNeeded()
        migrateAnisetteIdentityIfNeeded()
    }
    
    /// One-time identity bump from the 27.0 Client-Info stored by the previous
    /// build, which Apple rejects alongside the Xcode headers (-22410).
    static func migrateClientIdentityIfNeeded() {
        let defaults = UserDefaults.standard
        let revisionKey = "AnisetteClientIdentityRevision"
        guard defaults.integer(forKey: revisionKey) < 2 else { return }
        let stored = (defaults.string(forKey: "AnisetteCustomClientInfo") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isLegacy = stored.isEmpty
            || stored == legacyClientInfoOverride
            || stored.contains("26A5378j")
            || stored.contains(";27.0;")
        if isLegacy {
            defaults.set(defaultClientInfoOverride, forKey: "AnisetteCustomClientInfo")
            defaults.set(true, forKey: "AnisetteUseCustomClientInfo")
        }
        defaults.set(2, forKey: revisionKey)
    }
    
    /// One-time identity purge. Every adi.pb cached before this build was minted
    /// from the plain provisioning headers (no Xcode app headers, no serial), and
    /// Apple now refuses those identities at GsService2 init with -29004
    /// ("possible environment mismatch"). Dropping identifier + adi.pb forces a
    /// fresh provisioning session on the next sign-in, which now carries the
    /// Xcode header set (verified live: identities provisioned with it return
    /// ec=0 at init, the plain ones return -29004).
    static func migrateAnisetteIdentityIfNeeded() {
        let defaults = UserDefaults.standard
        let revisionKey = "AnisetteIdentityRevision"
        guard defaults.integer(forKey: revisionKey) < 3 else { return }
        if Keychain.shared.adiPb != nil || Keychain.shared.identifier != nil {
            Keychain.shared.adiPb = nil
            Keychain.shared.identifier = nil
            print("Cleared cached Anisette identity minted without the Xcode headers")
        }
        defaults.set(3, forKey: revisionKey)
    }
    
    private var hasReprovisionedThisAttempt = false
    
    func resetClientInfo() {
        clientInfo = nil
        userAgent = nil
        mdLu = nil
        deviceId = nil
    }
    
    /// Drops the cached identity so the next getAnisetteData() call runs a full
    /// provisioning session (new identifier, mdLu, device id and adi.pb).
    func rotateAnisetteIdentity() {
        Keychain.shared.adiPb = nil
        Keychain.shared.identifier = nil
        resetClientInfo()
        hasReprovisionedThisAttempt = false
        self.printOut("Cleared cached Anisette identity; a fresh one will be provisioned")
    }
    
    func getAnisetteData(refresh: Bool = false) async throws -> AnisetteData
    {
        let defaults = UserDefaults.standard
        let autoSelect = defaults.bool(forKey: "AnisetteAutoSelect")
        
        if !autoSelect {
            try updateServerURLFromPreferences()
            guard let serverURL = url else {
                throw "No valid Anisette Server URL is configured. Open Settings and enter a valid HTTPS URL."
            }
            self.printOut("Anisette URL: \(serverURL.absoluteString)")
            self.printOut("Auto server check is off; using the configured server only")
            self.hasReprovisionedThisAttempt = false
            return try await self.fetchAnisetteUsingCurrentServer()
        }
        
        let probes = await self.resolveHealthyServers()
        let healthy = probes.filter { $0.healthy && $0.url != nil }
        guard !healthy.isEmpty else {
            throw "No healthy Anisette server found. Check the SERVER LIST in Settings and your internet connection."
        }
        
        var lastError: Error?
        for probe in healthy {
            guard let candidateURL = probe.url else { continue }
            do {
                if self.url?.absoluteString != candidateURL.absoluteString {
                    self.url = candidateURL
                    self.resetClientInfo()
                    if Keychain.shared.adiPb != nil {
                        Keychain.shared.adiPb = nil
                        self.printOut("Cleared cached adi.pb because the Anisette server changed")
                    }
                }
                self.hasReprovisionedThisAttempt = false
                let ans = try await self.fetchAnisetteUsingCurrentServer()
                self.printOut("Anisette server locked: \(candidateURL.absoluteString)")
                return ans
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                let nsError = error as NSError
                self.printOut("Anisette server failed: \(candidateURL.absoluteString) (\(nsError.localizedDescription)); trying next")
            }
        }
        if let lastError = lastError {
            throw "All reachable Anisette servers failed to provision. Last error: \((lastError as NSError).localizedDescription)"
        }
        throw "All reachable Anisette servers failed to provision"
    }
    
    private func fetchAnisetteUsingCurrentServer() async throws -> AnisetteData {
        if let identifier = Keychain.shared.identifier,
           let adiPb = Keychain.shared.adiPb {
            return try await self.fetchAnisetteV3(identifier, adiPb)
        } else {
            return try await self.provision()
        }
    }
    
    // MARK: - SERVER LIST & PROBING
    
    static func normalizedServerURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        let lowered = text.lowercased()
        if !lowered.hasPrefix("http://") && !lowered.hasPrefix("https://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        if components.path == "/" { components.path = "" }
        return components.url
    }
    
    /// The single server URL field first, then every line of the list. Blank
    /// lines and lines starting with # are ignored; duplicates are dropped.
    static func configuredServerAddresses() -> [String] {
        let defaults = UserDefaults.standard
        var raw: [String] = []
        if let manual = defaults.string(forKey: "AnisetteServer") {
            raw.append(manual)
        }
        let listText = defaults.string(forKey: "AnisetteServerList") ?? defaultServerListText
        raw.append(contentsOf: listText.components(separatedBy: .newlines))
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let key = normalizedServerURL(trimmed)?.absoluteString.lowercased() ?? trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
    
    func resolveHealthyServers() async -> [ServerProbe] {
        let addresses = AnisetteDataHelper.configuredServerAddresses()
        let probes = await AnisetteDataHelper.probeAll(addresses, timeout: 8)
        self.printOut("Auto-checking \(addresses.count) Anisette server(s)")
        for probe in probes {
            if probe.healthy {
                self.printOut("  [OK] \(probe.address)")
            } else {
                self.printOut("  [FAIL] \(probe.address) — \(probe.detail)")
            }
        }
        return probes
    }
    
    static func probeAll(_ addresses: [String], timeout: TimeInterval) async -> [ServerProbe] {
        guard !addresses.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, ServerProbe).self) { group in
            for (index, address) in addresses.enumerated() {
                group.addTask {
                    (index, await AnisetteDataHelper.probeServerAddress(address, timeout: timeout))
                }
            }
            var slots = [ServerProbe?](repeating: nil, count: addresses.count)
            for await (index, probe) in group {
                if index >= 0 && index < slots.count {
                    slots[index] = probe
                }
            }
            return slots.compactMap { $0 }
        }
    }
    
    static func probeServerAddress(_ address: String, timeout: TimeInterval) async -> ServerProbe {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let serverURL = normalizedServerURL(trimmed) else {
            return ServerProbe(address: trimmed, url: nil, healthy: false, detail: "invalid URL")
        }
        var request = URLRequest(url: serverURL.appendingPathComponent("v3").appendingPathComponent("client_info"))
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 4
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(status) else {
                return ServerProbe(address: trimmed, url: serverURL, healthy: false, detail: "HTTP \(status)")
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                  let clientInfo = json["client_info"], !clientInfo.isEmpty,
                  let userAgent = json["user_agent"], !userAgent.isEmpty else {
                return ServerProbe(address: trimmed, url: serverURL, healthy: false, detail: "not an Anisette v3 server")
            }
            return ServerProbe(address: trimmed, url: serverURL, healthy: true, detail: "ok")
        } catch {
            let nsError = error as NSError
            let reason = nsError.domain == NSURLErrorDomain ? "network error \(nsError.code)" : nsError.localizedDescription
            return ServerProbe(address: trimmed, url: serverURL, healthy: false, detail: reason)
        }
    }
    
    // MARK: - CLIENT INFO REPAIR
    
    /// Collapses whitespace/newlines and restores the leading "<" (plus a
    /// missing ">" on the first field) so a hand-edited override still forms a
    /// valid Client-Info header.
    static func repairClientInfo(_ raw: String) -> String {
        let collapsed = raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        var value = collapsed
        if !value.hasPrefix("<") {
            value = "<" + value
        }
        if let nextOpen = value.dropFirst().firstIndex(of: "<") {
            let firstField = value[value.startIndex..<nextOpen]
            if !firstField.contains(">") {
                value.insert(">", at: nextOpen)
            }
        }
        return value
    }
    
    /// Apple's GSA edge answers 503 when Client-Info carries lowercase "macOS;".
    static func sanitizeClientInfo(_ value: String) -> String {
        var fixed = value
        fixed = fixed.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
        fixed = fixed.replacingOccurrences(of: " macOS;", with: " Mac OS X;")
        return fixed
    }
    
    // MARK: - COMMON
    
    func extractAnisetteData(_ data: Data, _ response: HTTPURLResponse?, v3: Bool) async throws -> AnisetteData {
        // Accept both string and numeric values; routing info is decoded as a
        // string further down, and servers differ on how they serialize it.
        guard let rawObject = try? JSONSerialization.jsonObject(with: data, options: []),
              let rawDictionary = rawObject as? [String: Any] else {
            throw "Invalid anisette (the returned data may not be in JSON)"
        }
        var json: [String: String] = [:]
        for (key, value) in rawDictionary {
            if let string = value as? String {
                json[key] = string
            } else if let number = value as? NSNumber {
                json[key] = number.stringValue
            }
        }
        
        if v3 {
            if json["result"] == "GetHeadersError" {
                let message = json["message"]
                self.printOut("Error getting V3 headers: \(message ?? "no message")")
                if !self.hasReprovisionedThisAttempt {
                    self.printOut("Resetting saved adi.pb and re-provisioning on the current server")
                    self.hasReprovisionedThisAttempt = true
                    Keychain.shared.adiPb = nil
                    return try await provision()
                } else {
                    throw message ?? "GetHeadersError"
                }
            }
        }
        
        if self.clientInfo == nil || self.mdLu == nil || self.deviceId == nil {
            try await fetchClientInfo()
        }
        
        // try to read out a dictionary
        // for some reason serial number isn't needed but it doesn't work unless it has a value
        var formattedJSON: [String: String] = ["deviceSerialNumber": "0"]
        if let machineID = json["X-Apple-I-MD-M"] { formattedJSON["machineID"] = machineID }
        if let oneTimePassword = json["X-Apple-I-MD"] { formattedJSON["oneTimePassword"] = oneTimePassword }
        if let routingInfo = json["X-Apple-I-MD-RINFO"] { formattedJSON["routingInfo"] = routingInfo }
        
        if v3 {
            formattedJSON["deviceDescription"] = self.clientInfo ?? ""
            formattedJSON["localUserID"] = self.mdLu ?? ""
            formattedJSON["deviceUniqueIdentifier"] = self.deviceId ?? ""
            
            // Generate date stuff on client. The literal Z means UTC — a local
            // timezone here skews the timestamp by the UTC offset and Apple
            // rejects the anisette headers.
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
            let dateString = formatter.string(from: Date())
            formattedJSON["date"] = dateString
            formattedJSON["locale"] = Locale.current.identifier
            formattedJSON["timeZone"] = TimeZone.current.abbreviation() ?? "GMT"
        } else {
            if let deviceDescription = json["X-MMe-Client-Info"] { formattedJSON["deviceDescription"] = deviceDescription }
            if let localUserID = json["X-Apple-I-MD-LU"] { formattedJSON["localUserID"] = localUserID }
            if let deviceUniqueIdentifier = json["X-Mme-Device-Id"] { formattedJSON["deviceUniqueIdentifier"] = deviceUniqueIdentifier }
            
            if let date = json["X-Apple-I-Client-Time"] { formattedJSON["date"] = date }
            if let locale = json["X-Apple-Locale"] { formattedJSON["locale"] = locale }
            if let timeZone = json["X-Apple-I-TimeZone"] { formattedJSON["timeZone"] = timeZone }
        }
        
        if let response = response,
           let version = response.value(forHTTPHeaderField: "Implementation-Version") {
            self.printOut("Implementation-Version: \(version)")
        } else { self.printOut("No Implementation-Version header") }
        
        self.printOut("Anisette used: \(formattedJSON)")
        self.printOut("Original JSON: \(json)")
        do {
            let jsonData = try JSONEncoder().encode(formattedJSON)
            let anisette = try JSONDecoder().decode(AnisetteData.self, from: jsonData)
            
            self.printOut("Anisette is valid!")
            return anisette
        } catch {
            self.printOut("Anisette is invalid!!!!")
            throw "Invalid anisette (the returned data may not have all the required fields)"
        }
    }
    
    
    // MARK: - V3: PROVISIONING
    
    func provision() async throws -> AnisetteData {
        try await fetchClientInfo()
        self.printOut("Getting provisioning URLs")
        var request = self.buildAppleRequest(url: URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        let (data, _) = try await self.dataWithRetry(for: request, attempts: 3, label: "provisioning lookup")
        if
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary<String, Dictionary<String, Any>>,
           let startProvisioningString = plist["urls"]?["midStartProvisioning"] as? String,
           let startProvisioningURL = URL(string: startProvisioningString),
           let endProvisioningString = plist["urls"]?["midFinishProvisioning"] as? String,
           let endProvisioningURL = URL(string: endProvisioningString) {
            self.startProvisioningURL = startProvisioningURL
            self.endProvisioningURL = endProvisioningURL
            self.printOut("startProvisioningURL: \(startProvisioningURL.absoluteString)")
            self.printOut("endProvisioningURL: \(endProvisioningURL.absoluteString)")
            var lastError: Error?
            for attempt in 1...3 {
                self.printOut("Starting a provisioning session")
                do {
                    return try await self.startProvisioningSession()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                    let nsError = error as NSError
                    if Task.isCancelled { throw CancellationError() }
                    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                        throw CancellationError()
                    }
                    if !self.isTransientNetworkError(error) || attempt == 3 {
                        throw error
                    }
                    self.printOut("Provisioning session attempt \(attempt) failed (\(nsError.localizedDescription)); retrying")
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
                }
            }
            throw lastError ?? "Provisioning session failed"
        } else {
            self.printOut("Apple didn't give valid URLs! Got response: \(String(data: data, encoding: .utf8) ?? "not utf8")")
            throw "Apple didn't give valid URLs. Please try again later"
        }
    }
    
    func startProvisioningSession() async throws -> AnisetteData {
        guard let baseURL = self.url else {
            throw "No Anisette Server Found!"
        }
        let provisioningSessionURL = self.webSocketURL(from: baseURL.appendingPathComponent("v3").appendingPathComponent("provisioning_session"))
        var wsRequest = URLRequest(url: provisioningSessionURL)
        // The handshake needs more than the old 5 s on a flaky route.
        wsRequest.timeoutInterval = 30
        let socket = URLSession.shared.webSocketTask(with: wsRequest)
        self.socket = socket
        socket.resume()
        try await self.receiveProvisioningMessages(from: socket)
        guard let identifier = Keychain.shared.identifier,
              let adiPb = Keychain.shared.adiPb else {
            throw "Provisioning finished without a saved Anisette identity"
        }
        return try await self.fetchAnisetteV3(identifier, adiPb)
    }

    private func receiveProvisioningMessages(from socket: URLSessionWebSocketTask) async throws {
        self.printOut("Connected")
        defer {
            socket.cancel(with: .normalClosure, reason: nil)
            if self.socket === socket {
                self.socket = nil
            }
        }
        
        while true {
            let message = try await socket.receive()
            switch message {
            case .string(let string):
                if try await handleProvisioningMessage(string, socket: socket) {
                    return
                }
            case .data:
                throw "The server sent binary data instead of text"
            @unknown default:
                throw "The server sent an unknown WebSocket message"
            }
        }
    }
    
    private func handleProvisioningMessage(_ string: String, socket: URLSessionWebSocketTask) async throws -> Bool {
        guard let data = string.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw "The server didn't give valid JSON"
        }
        
        guard let result = json["result"] as? String else {
            self.printOut("The server didn't give us a result")
            throw "The server didn't give us a result"
        }
        
        self.printOut("Received result: \(result)")
        switch result {
        case "GiveIdentifier":
            self.printOut("Giving identifier")
            try await socket.sendJSON(["identifier": Keychain.shared.identifier!])
            
        case "GiveStartProvisioningData":
            self.printOut("Getting start provisioning data")
            let spim = try await self.fetchStartProvisioningData()
            self.printOut("Giving start provisioning data")
            try await socket.sendJSON(["spim": spim])
            
        case "GiveEndProvisioningData":
            self.printOut("Getting end provisioning data")
            guard let cpim = json["cpim"] as? String else {
                self.printOut("The server didn't give us a cpim")
                throw "The server didn't give us a cpim"
            }
            let endProvisioningData = try await self.fetchEndProvisioningData(cpim: cpim)
            self.printOut("Giving end provisioning data")
            try await socket.sendJSON(endProvisioningData)
            
        case "ProvisioningSuccess":
            self.printOut("Provisioning succeeded!")
            guard let adiPb = json["adi_pb"] as? String else {
                self.printOut("The server didn't give us an adi.pb file")
                throw "The server didn't give us an adi.pb file"
            }
            Keychain.shared.adiPb = adiPb
            return true
            
        default:
            if result.contains("Error") || result.contains("Invalid") || result == "ClosingPerRequest" || result == "Timeout" || result == "TextOnly" {
                self.printOut("Failing because of \(result)")
                throw result + (json["message"] as? String ?? "")
            }
        }
        
        return false
    }
    
    private func fetchStartProvisioningData() async throws -> String {
        try await fetchClientInfo()
        guard let startURL = self.startProvisioningURL else {
            throw "Missing start provisioning URL"
        }
        let body = [
            "Header": [String: Any](),
            "Request": [String: Any](),
        ]
        var request = self.buildAppleRequest(url: startURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        
        let (data, _) = try await self.dataWithRetry(for: request, attempts: 3, label: "startMachineProvisioning")
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary<String, Dictionary<String, Any>>,
           let spim = plist["Response"]?["spim"] as? String {
            return spim
        } else {
            self.printOut("Apple didn't give valid start provisioning data! Got response: \(String(data: data, encoding: .utf8) ?? "not utf8")")
            throw "Apple didn't give valid start provisioning data. Please try again later"
        }
    }
    
    private func fetchEndProvisioningData(cpim: String) async throws -> [String: String] {
        try await fetchClientInfo()
        guard let endURL = self.endProvisioningURL else {
            throw "Missing end provisioning URL"
        }
        let body = [
            "Header": [String: Any](),
            "Request": [
                "cpim": cpim,
            ],
        ]
        var request = self.buildAppleRequest(url: endURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        
        let (data, _) = try await self.dataWithRetry(for: request, attempts: 3, label: "finishMachineProvisioning")
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary<String, Dictionary<String, Any>>,
           let ptm = plist["Response"]?["ptm"] as? String,
           let tk = plist["Response"]?["tk"] as? String {
            return ["ptm": ptm, "tk": tk]
        } else {
            self.printOut("Apple didn't give valid end provisioning data! Got response: \(String(data: data, encoding: .utf8) ?? "not utf8")")
            throw "Apple didn't give valid end provisioning data. Please try again later"
        }
    }
    
    private func webSocketURL(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        
        switch components.scheme {
        case "https":
            components.scheme = "wss"
        case "http":
            components.scheme = "ws"
        default:
            break
        }
        
        return components.url ?? url
    }
    
    /// Apple stamps each anisette identity with the environment it was provisioned
    /// in. Identities minted from the plain lookup headers (no Xcode app headers,
    /// no serial) get refused at GsService2 init with -29004 "possible environment
    /// mismatch", so the provisioning requests carry the same header set as the
    /// Apple ID login.
    static let xcodeAppHeaders: [(String, String)] = [
        ("X-Apple-Client-App-Name", "Xcode"),
        ("X-Apple-I-Client-Bundle-Id", "com.apple.dt.Xcode"),
        ("X-Xcode-Version", "27.0 (27A5218g)"),
        ("X-Apple-App-Info", "com.apple.gs.xcode.auth"),
        ("X-Apple-I-SRL-NO", "C02000000000")
    ]

    func buildAppleRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(self.clientInfo ?? "", forHTTPHeaderField: "X-Mme-Client-Info")
        request.setValue(self.userAgent ?? "", forHTTPHeaderField: "User-Agent")
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")

        request.setValue(self.mdLu ?? "", forHTTPHeaderField: "X-Apple-I-MD-LU")
        request.setValue(self.deviceId ?? "", forHTTPHeaderField: "X-Mme-Device-Id")
        for (field, value) in AnisetteDataHelper.xcodeAppHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        let dateString = formatter.string(from: Date())
        request.setValue(dateString, forHTTPHeaderField: "X-Apple-I-Client-Time")
        request.setValue(Locale.current.identifier, forHTTPHeaderField: "X-Apple-Locale")
        request.setValue(TimeZone.current.abbreviation() ?? "GMT", forHTTPHeaderField: "X-Apple-I-TimeZone")
        return request
    }
    
    // MARK: - RETRY HELPERS
    
    private func isTransientNetworkError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch nsError.code {
        case NSURLErrorTimedOut,
             NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorNotConnectedToInternet,
             NSURLErrorResourceUnavailable,
             NSURLErrorInternationalRoamingOff,
             NSURLErrorDataNotAllowed,
             NSURLErrorSecureConnectionFailed,
             NSURLErrorCannotLoadFromNetwork:
            return true
        default:
            return false
        }
    }
    
    private func dataWithRetry(for request: URLRequest, attempts: Int = 3, label: String = "request") async throws -> (Data, URLResponse) {
        let total = max(1, attempts)
        var lastError: Error?
        for attempt in 1...total {
            do {
                return try await URLSession.shared.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let nsError = error as NSError
                if Task.isCancelled || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                    throw CancellationError()
                }
                lastError = error
                if !self.isTransientNetworkError(error) || attempt == total {
                    throw error
                }
                self.printOut("\(label) attempt \(attempt) failed (\(nsError.localizedDescription)); retrying")
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
            }
        }
        throw lastError ?? "\(label) failed"
    }
    
    // MARK: - V3: FETCHING
    
    /// Synchronizes the URL edited in Settings with the helper. Used when the
    /// auto-checking server list is switched off.
    private func updateServerURLFromPreferences() throws {
        let rawValue = UserDefaults.standard.string(forKey: "AnisetteServer") ?? "https://ani.jkcoxson.com"
        guard let configuredURL = AnisetteDataHelper.normalizedServerURL(rawValue) else {
            throw "Invalid Anisette Server URL. Use a full URL such as https://ani.jkcoxson.com."
        }

        if self.url?.absoluteString != configuredURL.absoluteString {
            self.url = configuredURL
            resetClientInfo()
            self.printOut("Anisette server changed; cleared cached client identity")
        }
    }

    func fetchClientInfo() async throws {
        if self.clientInfo != nil && self.userAgent != nil &&
            self.mdLu != nil && self.deviceId != nil && Keychain.shared.identifier != nil {
            self.printOut("Using cached Anisette client identity for the configured server")
            return
        }

        guard let serverURL = self.url else {
            throw "No Anisette Server Found!"
        }

        // The client identity must match the server that generated Anisette.
        // Do not hard-code a Mac identity for a Windows Anisette endpoint.
        let clientInfoURL = serverURL.appendingPathComponent("v3").appendingPathComponent("client_info")
        var request = URLRequest(url: clientInfoURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        let (data, response) = try await self.dataWithRetry(for: request, attempts: 3, label: "client_info")

        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            self.printOut("Anisette client_info endpoint returned HTTP \(status)")
            throw "Unable to read client_info from the configured Anisette server (HTTP \(status)). Check the server URL and try a compatible Anisette v3 server."
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let serverClientInfo = json["client_info"], !serverClientInfo.isEmpty,
              let serverUserAgent = json["user_agent"], !serverUserAgent.isEmpty else {
            self.printOut("Anisette client_info response was missing client_info or user_agent")
            throw "The configured Anisette server did not return valid v3 client_info and user_agent values."
        }

        // SideStore-style client identity overrides. Empty/disabled overrides
        // keep the identity advertised by the selected Anisette server.
        let defaults = UserDefaults.standard
        let rawCustomClientInfo = defaults.string(forKey: "AnisetteCustomClientInfo") ?? ""
        let customClientInfo = AnisetteDataHelper.repairClientInfo(rawCustomClientInfo)
        let customUserAgent = defaults.string(forKey: "AnisetteCustomUserAgent")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let useCustomClientInfo = defaults.bool(forKey: "AnisetteUseCustomClientInfo")
        let useCustomUserAgent = defaults.bool(forKey: "AnisetteUseCustomUserAgent")

        let usesOverride = useCustomClientInfo && !customClientInfo.isEmpty
        let chosenClientInfo = usesOverride ? customClientInfo : serverClientInfo
        let sanitizedClientInfo = AnisetteDataHelper.sanitizeClientInfo(chosenClientInfo)
        self.clientInfo = sanitizedClientInfo
        self.userAgent = useCustomUserAgent && !customUserAgent.isEmpty
            ? customUserAgent : serverUserAgent
        if usesOverride && customClientInfo != rawCustomClientInfo.trimmingCharacters(in: .whitespacesAndNewlines) {
            self.printOut("Repaired malformed Client-Info override before use")
        }
        if sanitizedClientInfo != chosenClientInfo {
            self.printOut("Patched lowercase macOS token in Client-Info for Apple GSA compatibility")
        }
        self.printOut("Loaded Anisette identity from configured server")
        self.printOut("Client-Info source: \(usesOverride ? "custom override" : "server default")")
        self.printOut("User-Agent source: \(useCustomUserAgent && !customUserAgent.isEmpty ? "custom override" : "server default")")
        self.printOut("Client-Info: \(self.clientInfo ?? "")")
        self.printOut("User-Agent: \(self.userAgent ?? "")")

        if Keychain.shared.identifier == nil {
            self.printOut("Generating identifier")
            var bytes = [Int8](repeating: 0, count: 16)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else {
                self.printOut("ERROR GENERATING IDENTIFIER!!! \(status)")
                throw "Couldn't generate identifier"
            }
            Keychain.shared.identifier = Data(bytes: &bytes, count: bytes.count).base64EncodedString()
        }

        guard let identifier = Keychain.shared.identifier,
              let decoded = Data(base64Encoded: identifier), decoded.count == 16 else {
            Keychain.shared.identifier = nil
            throw "The saved Anisette identifier is invalid. Tap Clean Up Keychain and try again."
        }
        self.mdLu = decoded.sha256().hexEncodedString()
        let uuid: UUID = decoded.object()
        self.deviceId = uuid.uuidString.uppercased()
        self.printOut("Anisette identity identifiers initialized")
    }
    
    func fetchAnisetteV3(_ identifier: String, _ adiPb: String) async throws -> AnisetteData {
        try await fetchClientInfo()
        guard let baseURL = self.url else {
            throw "No Anisette Server Found!"
        }
        self.printOut("Fetching anisette V3")
        var request = URLRequest(url: baseURL.appendingPathComponent("v3").appendingPathComponent("get_headers"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "identifier": identifier,
            "adi_pb": adiPb
        ], options: [])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await self.dataWithRetry(for: request, attempts: 3, label: "get_headers")
        
        return try await self.extractAnisetteData(data, response as? HTTPURLResponse, v3: true)
    }
    
    
    private func printOut(_ text: String?){
        let isInternalLoggingEnabled = true
        if(isInternalLoggingEnabled){
            // logging enabled, so log it
            if let loggingFunc {
                loggingFunc(text ?? "\n")
            } else {
                text.map{ _ in print(text!) } ?? print()
            }

        }
    }
}

extension URLSessionWebSocketTask {
    func sendJSON(_ dictionary: [String: String]) async throws {
        let data = try JSONSerialization.data(withJSONObject: dictionary, options: [])
        try await self.send(.string(String(data: data, encoding: .utf8)!))
    }
}

extension Data {
    // https://stackoverflow.com/a/25391020
    func sha256() -> Data {
        Data(SHA256.hash(data: self))
    }
    
    // https://stackoverflow.com/a/40089462
    func hexEncodedString() -> String {
        return self.map { String(format: "%02hhX", $0) }.joined()
    }
    
    // https://stackoverflow.com/a/59127761
    func object<T>() -> T { self.withUnsafeBytes { $0.load(as: T.self) } }
}
