import LoopKit
import SwiftUI

class Eversense365AuthViewModel: ObservableObject {
    @Published var username: String = ""
    @Published var password: String = ""
    @Published var error: String = ""
    @Published var isLoading: Bool = false
    @Published var apiZone: EversenseApiZone = .US

    let is365: Bool
    let nextStep: () -> Void
    private let cgmManager: EversenseCGMManager
    private var loginTask: Task<Void, Never>?
    init(_ cgmManager: EversenseCGMManager, _ is365: Bool, _ nextStep: @escaping () -> Void) {
        self.cgmManager = cgmManager
        self.is365 = is365
        self.nextStep = nextStep
    }

    deinit {
        loginTask?.cancel()
    }

    func login() {
        isLoading = true
        loginTask = Task { [weak self] in
            guard let self else {
                return
            }

            do {
                cgmManager.updateState { $0.apiZone = self.apiZone }

                let response = try await AuthenticationApi.login(cgmManager: cgmManager, username: username, password: password)

                // Validate before storing: a non-positive expires_in would put
                // the token straight into the past.
                guard let tokenExpiration = response.tokenExpiration else {
                    throw NSError(domain: "Auth response contained an invalid expires_in", code: -1)
                }

                // Throws on failure so a keychain write that didn't stick can't
                // advance onboarding with missing credentials. Merge-write: the
                // account credentials and the fresh token replace the stored
                // ones; the device key pair and certificate survive a re-login.
                try cgmManager.keychain.updateEversenseCredentials { stored in
                    stored.username = self.username
                    stored.password = self.password
                    stored.accessToken = response.accessToken
                    stored.accessTokenExpiration = tokenExpiration
                }

                await MainActor.run {
                    self.isLoading = false
                    self.nextStep()
                }
            } catch {
                await MainActor.run {
                    self.error = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }

    func openRegistrationUrl() {
        if let url = URL(string: apiZone.registerUrl) {
            UIApplication.shared.open(url)
        } else {
            error = "Could not open registration link..."
        }
    }

    func openForgotPasswordUrl() {
        if let url = URL(string: apiZone.forgotPasswordUrl) {
            UIApplication.shared.open(url)
        } else {
            error = "Could not open forgot password link..."
        }
    }
}
