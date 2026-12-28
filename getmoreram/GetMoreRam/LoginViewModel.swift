//
//  LoginViewModel.swift
//  GetMoreRam
//
//  Created by s s on 2025/3/15.
//
import SwiftUI
import StosSign_API
import StosSign_Auth
import StosSign_Common

@MainActor
class LoginViewModel: ObservableObject {
    @Published var appleID = ""
    @Published var password = ""
    @Published var needVerificationCode = false
    @Published var verificationCode = ""
    @Published var loginModalShow = false
    @Published var teamSelectionShow = false
    @Published var isLoginInProgress = false
    @Published private(set) var isVerificationCodeSubmitting = false
    @Published var logs = ""
    @Published var availableTeams: [Team] = []
    
    private var verificationCodeHandler: ((String?) -> Void)?
    private var isAuthenticationCancellationRequested = false
    
    func submitVerificationCode() {
        guard !isVerificationCodeSubmitting,
              let verificationCodeHandler else { return }

        self.verificationCodeHandler = nil
        isVerificationCodeSubmitting = true
        verificationCodeHandler(verificationCode)
    }

    func cancelAuthentication() {
        guard isLoginInProgress else { return }

        isAuthenticationCancellationRequested = true

        let verificationCodeHandler = verificationCodeHandler
        self.verificationCodeHandler = nil
        needVerificationCode = false
        verificationCode = ""
        isVerificationCodeSubmitting = false

        verificationCodeHandler?(nil)
    }
    
    func authenticate() async throws -> Bool {
        if isLoginInProgress {
            return false
        }
        
        logs = ""
        isLoginInProgress = true
        isAuthenticationCancellationRequested = false
        
        func logging(text: String) {
            Task { @MainActor [weak self] in
                self?.logs.append("\(text)\n")
            }
        }
        
        AnisetteDataHelper.shared.loggingFunc = logging

        defer {
            verificationCodeHandler = nil
            appleID = ""
            password = ""
            needVerificationCode = false
            verificationCode = ""
            isLoginInProgress = false
            isVerificationCodeSubmitting = false
            isAuthenticationCancellationRequested = false
        }

        var lastIdentityError: Error?
        for identityAttempt in 1...Self.maxAnisetteIdentityAttempts {
            do {
                let anisetteData = try await AnisetteDataHelper.shared.getAnisetteData()

                let (account, session) = try await AppleAPI.shared.authenticate(appleID: appleID, password: password, anisetteData: anisetteData) { [weak self] completionHandler in
                    guard let self else {
                        completionHandler(nil)
                        return
                    }

                    self.prepareForVerification(using: completionHandler)
                }

                guard !isAuthenticationCancellationRequested else {
                    throw CancellationError()
                }

                logging(text: "Successfully signed in")

                DataManager.shared.model.account = account
                DataManager.shared.model.session = session
                Keychain.shared.appleIDEmailAddress = appleID
                Keychain.shared.appleIDPassword = password

                let teams = try await fetchTeams(for: account, session: session)
                logging(text: "Successfully fetched teams")
                availableTeams = teams

                return true
            } catch {
                if isAuthenticationCancellationRequested || error is CancellationError {
                    throw CancellationError()
                }
                if identityAttempt < Self.maxAnisetteIdentityAttempts, Self.isAnisetteEnvironmentMismatch(error) {
                    logging(text: "Apple refused this anisette identity (-29004 environment mismatch); provisioning a fresh one (\(identityAttempt + 1)/\(Self.maxAnisetteIdentityAttempts))")
                    lastIdentityError = error
                    AnisetteDataHelper.shared.rotateAnisetteIdentity()
                    continue
                }
                print(error)
                throw error
            }
        }
        throw lastIdentityError ?? AppleAPIError.unknown
    }

    /// GsService2 answers -29004 ("This action could not be completed due to
    /// possible environment mismatch.") when Apple refuses the anisette identity.
    /// The fix every current sideloader uses is a fresh identity, not a retry
    /// with the same one.
    private static let maxAnisetteIdentityAttempts = 12

    private static func isAnisetteEnvironmentMismatch(_ error: Error) -> Bool {
        if let apiError = error as? AppleAPIError,
           case .customError(let code, let message) = apiError {
            return code == -29004 || message.contains("-29004")
        }
        return "\(error)".contains("-29004")
    }

    private func prepareForVerification(using handler: @escaping (String?) -> Void) {
        guard !isAuthenticationCancellationRequested else {
            handler(nil)
            return
        }

        verificationCodeHandler = handler
        verificationCode = ""
        needVerificationCode = true
        isVerificationCodeSubmitting = false
    }
    
    func fetchTeams(for account: Account, session: AppleAPISession) async throws -> [Team]
    {

        let fetchedTeams = try await AppleAPI.shared.fetchTeamsForAccount(account: account, session: session)
        guard !fetchedTeams.isEmpty else {
            throw "Unable to Fetch Team!"
        }
        
        return fetchedTeams
    }
}
