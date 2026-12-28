#!/usr/bin/env python3
"""Patch the resolved StosSign SPM checkout for GetMoreRam.

Apple's GsService2 endpoint now answers the legacy AuthKit fingerprint baked
into StosSign with error -20970 ("Your account information was entered
incorrectly."). The pinned StosSign checkout (01dd7bc) needs three fixes:

  1. GsService2 login requests must carry the Xcode bundle header set
     (X-Apple-Client-App-Name, X-Apple-I-Client-Bundle-Id, X-Xcode-Version,
     X-Apple-App-Info, X-Apple-I-SRL-NO) together with a current Mac
     Client-Info (<MacBookPro17,1> <Mac OS X;27.2.1;26B131> ...).
  2. The 2FA requests must use that same header set plus anisette headers
     instead of the old Xcode User-Agent / stale Client-Info mix.
  3. The legacy XML SMS flow (/auth/verify/phone/put) is replaced with the
     current JSON flow (/auth -> PUT /auth/verify/phone ->
     POST /auth/verify/phone/securitycode), and the trusted-device code
     request checks its HTTP status.

Run after `xcodebuild -resolvePackageDependencies` and before building.
Idempotent; exits non-zero when an anchor is missing so CI fails instead of
shipping an unpatched login.
"""
from pathlib import Path
import sys

CANDIDATES = [
    Path('.build/SourcePackages/checkouts/StosSign/Sources/StosSign_Auth/Authentication.swift'),
]
# Xcode's normal DerivedData package cache.
home = Path.home()
for root in (home / 'Library/Developer/Xcode/DerivedData',):
    if root.exists():
        CANDIDATES.extend(root.glob('*/SourcePackages/checkouts/StosSign/Sources/StosSign_Auth/Authentication.swift'))

if len(sys.argv) > 1:
    CANDIDATES.insert(0, Path(sys.argv[1]))

MARKER = 'getMoreRamGSAHeaders'

HELPERS_ANCHOR = r'''    public static let dateFormatter = ISO8601DateFormatter()
    
    public static func authenticate(
'''

HELPERS_NEW = r'''    public static let dateFormatter = ISO8601DateFormatter()
    
    // MARK: - GetMoreRam GSA compatibility
    
    /// Current Mac Client-Info accepted by GsService2 together with the Xcode
    /// app-info headers below. The legacy AuthKit fingerprint gets -20970.
    public static let getMoreRamGSAClientInfo = "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    public static let getMoreRamGSAUserAgent = "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0"
    
    /// Xcode-style header set for GsService2. Apple answers -20970 unless the
    /// Xcode bundle headers and the updated Client-Info travel together.
    public static func getMoreRamGSAHeaders() -> [String: String] {
        return [
            "Content-Type": "text/x-xml-plist",
            "Accept": "text/x-xml-plist",
            "X-Mme-Client-Info": getMoreRamGSAClientInfo,
            "User-Agent": getMoreRamGSAUserAgent,
            "X-Apple-Client-App-Name": "Xcode",
            "X-Apple-I-Client-Bundle-Id": "com.apple.dt.Xcode",
            "X-Xcode-Version": "27.0 (27A5218g)",
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Apple-I-SRL-NO": "C02000000000",
            "Connection": "close"
        ]
    }
    
    /// Anisette + identity-token headers for the 2FA endpoints. sms=true swaps
    /// the plist content type for the JSON one used under gsa.apple.com/auth.
    public static func getMoreRamTwoFactorHeaders(
        dsid: String,
        idmsToken: String,
        anisetteData: AnisetteData,
        sms: Bool
    ) -> [String: String] {
        var headers = getMoreRamGSAHeaders()
        if sms {
            headers["Content-Type"] = "application/json"
            headers["Accept"] = "application/json"
        }
        headers["X-Apple-Identity-Token"] = "\(dsid):\(idmsToken)".data(using: .utf8)?.base64EncodedString() ?? ""
        headers["X-Apple-I-MD-M"] = anisetteData.machineID
        headers["X-Apple-I-MD"] = anisetteData.oneTimePassword
        headers["X-Apple-I-MD-LU"] = anisetteData.localUserID
        headers["X-Apple-I-MD-RINFO"] = "\(anisetteData.routingInfo)"
        headers["X-Mme-Device-Id"] = anisetteData.deviceUniqueIdentifier
        headers["X-Apple-I-Client-Time"] = dateFormatter.string(from: anisetteData.date)
        headers["X-Apple-Locale"] = anisetteData.locale.identifier
        headers["X-Apple-I-TimeZone"] = anisetteData.timeZone.abbreviation() ?? "PST"
        return headers
    }
    
    private static func getMoreRamServiceErrorPayload(_ data: Data) -> [String: Any]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errors = json["serviceErrors"] as? [[String: Any]],
              let first = errors.first else { return nil }
        return first
    }
    
    private static func getMoreRamServiceErrorCode(_ data: Data) -> Int? {
        guard let first = getMoreRamServiceErrorPayload(data) else { return nil }
        if let code = first["code"] as? String { return Int(code) }
        if let code = first["code"] as? Int { return code }
        return nil
    }
    
    private static func getMoreRamServiceErrorMessage(_ data: Data) -> String? {
        guard let first = getMoreRamServiceErrorPayload(data) else { return nil }
        let title = first["title"] as? String ?? ""
        let message = first["message"] as? String ?? ""
        let combined = [title, message].filter { !$0.isEmpty }.joined(separator: " - ")
        let code = first["code"].map { "\($0)" } ?? ""
        if combined.isEmpty {
            return code.isEmpty ? nil : "Apple service error \(code)"
        }
        return code.isEmpty ? combined : "\(combined) (\(code))"
    }
    
    public static func authenticate(
'''

GSA_SEND_DATA_OLD = r'''        let (data, _) = try await AppleAPI.shared.session.data(for: request)
        
        guard let responseDictionary = try PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any],
              let dictionary = responseDictionary["Response"] as? [String: Any],
'''

GSA_SEND_DATA_NEW = r'''        let (data, sendHTTPResponse) = try await AppleAPI.shared.session.data(for: request)
        if let http = sendHTTPResponse as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppleAPIError.customError(code: http.statusCode, message: "Apple sign-in service returned HTTP \(http.statusCode)")
        }
        
        guard let responseDictionary = try PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any],
              let dictionary = responseDictionary["Response"] as? [String: Any],
'''

GSA_HEADERS_OLD = r'''        var httpHeaders = [
            "Content-Type": "text/x-xml-plist",
            "X-MMe-Client-Info": anisetteData.deviceDescription,
            "Accept": "*/*",
            "User-Agent": "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.dt.Xcode/26.0)",
            "Connection": "close"
        ]
'''

GSA_HEADERS_NEW = r'''        let httpHeaders = getMoreRamGSAHeaders()
'''

TWO_FACTOR_HEADERS_OLD = r'''        let identityToken = "\(dsid):\(idmsToken)"
        let encodedIdentityToken = identityToken.data(using: .utf8)?.base64EncodedString() ?? ""
        
        let httpHeaders = [
            "Accept": "application/x-buddyml",
            "Accept-Language": "en-us",
            "Content-Type": "application/x-plist",
            "User-Agent": "Xcode",
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Xcode-Version": "27.0 (27A5218g)",
            "X-Apple-Identity-Token": encodedIdentityToken,
            "X-Apple-I-MD-M": anisetteData.machineID,
            "X-Apple-I-MD": anisetteData.oneTimePassword,
            "X-Apple-I-MD-LU": anisetteData.localUserID,
            "X-Apple-I-MD-RINFO": "\(anisetteData.routingInfo)",
            "X-Mme-Device-Id": anisetteData.deviceUniqueIdentifier,
            "X-MMe-Client-Info": anisetteData.deviceDescription,
            "X-Apple-I-Client-Time": dateFormatter.string(from: anisetteData.date),
            "X-Apple-Locale": anisetteData.locale.identifier,
            "X-Apple-I-TimeZone": anisetteData.timeZone.abbreviation() ?? "PST",
            "Connection": "close"
        ]
        
        var request = URLRequest(url: url)
        httpHeaders.forEach { request.addValue($0.value, forHTTPHeaderField: $0.key) }
        
        return request
'''

TWO_FACTOR_HEADERS_NEW = r'''        let httpHeaders = getMoreRamTwoFactorHeaders(
            dsid: dsid,
            idmsToken: idmsToken,
            anisetteData: anisetteData,
            sms: false
        )
        
        var request = URLRequest(url: url)
        httpHeaders.forEach { request.addValue($0.value, forHTTPHeaderField: $0.key) }
        
        return request
'''

TRUSTED_SEND_OLD = r'''        let request = makeTwoFactorCodeRequest(
            url: requestURL,
            dsid: dsid,
            idmsToken: idmsToken,
            anisetteData: anisetteData
        )
        
        let (_, _) = try await AppleAPI.shared.session.data(for: request)
        
        let verificationCode = try await withCheckedThrowingContinuation { continuation in
'''

TRUSTED_SEND_NEW = r'''        let request = makeTwoFactorCodeRequest(
            url: requestURL,
            dsid: dsid,
            idmsToken: idmsToken,
            anisetteData: anisetteData
        )
        
        let (_, sendResponse) = try await AppleAPI.shared.session.data(for: request)
        guard let sendHTTP = sendResponse as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(sendHTTP.statusCode) else {
            throw AppleAPIError.customError(
                code: sendHTTP.statusCode,
                message: "Trusted device code request failed (HTTP \(sendHTTP.statusCode))"
            )
        }
        
        let verificationCode = try await withCheckedThrowingContinuation { continuation in
'''

SECURITY_CODE_OLD = r'''        verifyRequest.allHTTPHeaderFields?["security-code"] = code
'''

SECURITY_CODE_NEW = r'''        verifyRequest.setValue(code, forHTTPHeaderField: "security-code")
'''

VERIFY_DATA_OLD = r'''        let (data, _) = try await AppleAPI.shared.session.data(for: verifyRequest)
        
        guard let responseDictionary = try PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        
        let errorCode = responseDictionary["ec"] as? Int ?? 0
        guard errorCode == 0 else {
            switch errorCode {
            case -21669:
                throw AppleAPIError.incorrectVerificationCode
            default:
                guard let errorDescription = responseDictionary["em"] as? String else {
                    throw AppleAPIError.unknown
                }
                
                let localizedDescription = errorDescription + " (\(errorCode))"
                throw AppleAPIError.customError(code: errorCode, message: errorDescription)
            }
        }
'''

VERIFY_DATA_NEW = r'''        let (data, verifyHTTPResponse) = try await AppleAPI.shared.session.data(for: verifyRequest)
        guard let verifyHTTP = verifyHTTPResponse as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(verifyHTTP.statusCode) else {
            throw AppleAPIError.customError(
                code: verifyHTTP.statusCode,
                message: "Verification failed (HTTP \(verifyHTTP.statusCode))"
            )
        }
        
        guard let responseDictionary = try PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        
        let statusDictionary = responseDictionary["Status"] as? [String: Any] ?? responseDictionary
        let errorCode = statusDictionary["ec"] as? Int ?? 0
        guard errorCode == 0 else {
            switch errorCode {
            case -21669:
                throw AppleAPIError.incorrectVerificationCode
            default:
                let errorDescription = statusDictionary["em"] as? String ?? "Verification failed"
                let localizedDescription = errorDescription + " (\(errorCode))"
                throw AppleAPIError.customError(code: errorCode, message: localizedDescription)
            }
        }
'''

SMS_OLD = r'''    public static func requestSMSTwoFactorCode(
        dsid: String,
        idmsToken: String,
        anisetteData: AnisetteData,
        verificationHandler: @escaping (@escaping (String?) -> Void) async -> Void
    ) async throws {
        let requestURL = URL(string: "https://gsa.apple.com/auth/verify/phone/put?mode=sms")!
        let verifyURL = URL(string: "https://gsa.apple.com/auth/verify/phone/securitycode?referrer=/auth/verify/phone/put")!
        
        var request = makeTwoFactorCodeRequest(
            url: requestURL,
            dsid: dsid,
            idmsToken: idmsToken,
            anisetteData: anisetteData
        )
        request.httpMethod = "POST"
        
        let bodyXML = [
            "serverInfo": [
                "phoneNumber.id": "1"
            ]
        ] as [String: Any]
        
        let bodyData = try PropertyListSerialization.data(
            fromPropertyList: bodyXML,
            format: .xml,
            options: 0
        )
        request.httpBody = bodyData
        
        let (_, _) = try await AppleAPI.shared.session.data(for: request)
        
        let verificationCode = try await withCheckedThrowingContinuation { continuation in
            Task {
                await verificationHandler { code in
                    continuation.resume(returning: code)
                }
            }
        }
        
        guard let code = verificationCode else {
            throw AppleAPIError.requiresTwoFactorAuthentication
        }
        
        var verifyRequest = makeTwoFactorCodeRequest(
            url: verifyURL,
            dsid: dsid,
            idmsToken: idmsToken,
            anisetteData: anisetteData
        )
        verifyRequest.httpMethod = "POST"
        
        let verifyBodyXML = [
            "securityCode.code": code,
            "serverInfo": [
                "mode": "sms",
                "phoneNumber.id": "1"
            ]
        ] as [String: Any]
        
        let verifyBodyData = try PropertyListSerialization.data(
            fromPropertyList: verifyBodyXML,
            format: .xml,
            options: 0
        )
        verifyRequest.httpBody = verifyBodyData
        
        let (_, response) = try await AppleAPI.shared.session.data(for: verifyRequest)
        
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200,
              httpResponse.allHeaderFields.keys.contains("X-Apple-PE-Token")
        else {
            throw AppleAPIError.incorrectVerificationCode
        }
    }
'''

SMS_NEW = r'''    public static func requestSMSTwoFactorCode(
        dsid: String,
        idmsToken: String,
        anisetteData: AnisetteData,
        verificationHandler: @escaping (@escaping (String?) -> Void) async -> Void
    ) async throws {
        let session = AppleAPI.shared.session
        
        // 1. Read the account's trusted phone numbers from the secondary-auth service.
        var listRequest = URLRequest(url: URL(string: "https://gsa.apple.com/auth")!)
        listRequest.httpMethod = "GET"
        getMoreRamTwoFactorHeaders(dsid: dsid, idmsToken: idmsToken, anisetteData: anisetteData, sms: true)
            .forEach { listRequest.addValue($0.value, forHTTPHeaderField: $0.key) }
        
        let (listData, listResponse) = try await session.data(for: listRequest)
        guard let listHTTP = listResponse as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(listHTTP.statusCode) else {
            let message = getMoreRamServiceErrorMessage(listData) ?? "Unable to load trusted phone numbers (HTTP \(listHTTP.statusCode))"
            throw AppleAPIError.customError(code: getMoreRamServiceErrorCode(listData) ?? listHTTP.statusCode, message: message)
        }
        guard let listJSON = try? JSONSerialization.jsonObject(with: listData) as? [String: Any],
              let numbers = listJSON["trustedPhoneNumbers"] as? [[String: Any]],
              let firstNumber = numbers.first,
              let phoneNumberID = firstNumber["id"] as? Int else {
            throw AppleAPIError.customError(code: -1, message: "No trusted phone number is available for SMS verification")
        }
        
        // 2. Ask Apple to send an SMS code to the first trusted number.
        var sendRequest = URLRequest(url: URL(string: "https://gsa.apple.com/auth/verify/phone")!)
        sendRequest.httpMethod = "PUT"
        sendRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "phoneNumber": ["id": phoneNumberID],
            "mode": "sms"
        ], options: [])
        getMoreRamTwoFactorHeaders(dsid: dsid, idmsToken: idmsToken, anisetteData: anisetteData, sms: true)
            .forEach { sendRequest.addValue($0.value, forHTTPHeaderField: $0.key) }
        
        let (sendData, sendResponse) = try await session.data(for: sendRequest)
        let sendStatus = (sendResponse as? HTTPURLResponse)?.statusCode ?? -1
        if !(200..<300).contains(sendStatus) {
            // HTTP 412 with a challenge payload means an SMS challenge is already active.
            var challengeIsActive = false
            if sendStatus == 412,
               let challenge = try? JSONSerialization.jsonObject(with: sendData) as? [String: Any],
               challenge["mode"] as? String == "sms",
               challenge["type"] as? String == "verification" {
                challengeIsActive = true
            }
            if !challengeIsActive {
                let message = getMoreRamServiceErrorMessage(sendData) ?? "SMS code request failed (HTTP \(sendStatus))"
                throw AppleAPIError.customError(code: getMoreRamServiceErrorCode(sendData) ?? sendStatus, message: message)
            }
        }
        
        // 3. Wait for the code from the UI.
        let verificationCode = try await withCheckedThrowingContinuation { continuation in
            Task {
                await verificationHandler { code in
                    continuation.resume(returning: code)
                }
            }
        }
        
        guard let code = verificationCode else {
            throw AppleAPIError.requiresTwoFactorAuthentication
        }
        
        // 4. Submit the code to the JSON security-code endpoint.
        var verifyRequest = URLRequest(url: URL(string: "https://gsa.apple.com/auth/verify/phone/securitycode")!)
        verifyRequest.httpMethod = "POST"
        verifyRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "securityCode": ["code": code],
            "phoneNumber": ["id": phoneNumberID],
            "mode": "sms"
        ], options: [])
        getMoreRamTwoFactorHeaders(dsid: dsid, idmsToken: idmsToken, anisetteData: anisetteData, sms: true)
            .forEach { verifyRequest.addValue($0.value, forHTTPHeaderField: $0.key) }
        
        let (verifyData, verifyResponse) = try await session.data(for: verifyRequest)
        let verifyStatus = (verifyResponse as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(verifyStatus) else {
            let errorCode = getMoreRamServiceErrorCode(verifyData) ?? verifyStatus
            if errorCode == -21669 {
                throw AppleAPIError.incorrectVerificationCode
            }
            let message = getMoreRamServiceErrorMessage(verifyData) ?? "SMS code verification failed (HTTP \(verifyStatus))"
            throw AppleAPIError.customError(code: errorCode, message: message)
        }
    }
'''


def replace_once(text, old, new, label, path):
    count = text.count(old)
    if count != 1:
        raise SystemExit(
            f'ERROR: anchor "{label}" matched {count} times in {path} (expected 1). '
            'StosSign source drifted; update scripts/patch-stossign.py.'
        )
    return text.replace(old, new, 1)


def apply_patch(text, path):
    text = replace_once(text, HELPERS_ANCHOR, HELPERS_NEW, 'GSA helpers insertion', path)
    text = replace_once(text, GSA_SEND_DATA_OLD, GSA_SEND_DATA_NEW, 'sendAuthenticationRequest status check', path)
    text = replace_once(text, GSA_HEADERS_OLD, GSA_HEADERS_NEW, 'sendAuthenticationRequest headers', path)
    text = replace_once(text, TWO_FACTOR_HEADERS_OLD, TWO_FACTOR_HEADERS_NEW, 'makeTwoFactorCodeRequest headers', path)
    text = replace_once(text, TRUSTED_SEND_OLD, TRUSTED_SEND_NEW, 'trusted-device code send', path)
    text = replace_once(text, SECURITY_CODE_OLD, SECURITY_CODE_NEW, 'security-code header', path)
    text = replace_once(text, VERIFY_DATA_OLD, VERIFY_DATA_NEW, 'trusted-device validate parsing', path)
    text = replace_once(text, SMS_OLD, SMS_NEW, 'requestSMSTwoFactorCode', path)
    for marker in (
        'getMoreRamGSAHeaders()',
        'getMoreRamTwoFactorHeaders(',
        'gsa.apple.com/auth/verify/phone/securitycode',
        'Trusted device code request failed',
        'verifyRequest.setValue(code, forHTTPHeaderField: "security-code")',
    ):
        if marker not in text:
            raise SystemExit(f'ERROR: patched output missing expected marker {marker!r} in {path}')
    return text


def main():
    files = [p for p in CANDIDATES if p.is_file()]
    if not files:
        print('ERROR: StosSign Authentication.swift not found. Run xcodebuild -resolvePackageDependencies first.', file=sys.stderr)
        return 2
    for path in files:
        text = path.read_text()
        # Xcode's SourcePackages checkout files are read-only; make this one writable.
        path.chmod(0o644)
        if MARKER in text:
            print(f'StosSign already patched: {path}')
            continue
        patched = apply_patch(text, path)
        path.write_text(patched)
        print(f'Patched StosSign GSA auth + 2FA headers: {path}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
