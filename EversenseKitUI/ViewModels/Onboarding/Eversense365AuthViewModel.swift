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
        loginTask = Task { [weak self, cgmManager, username, password, apiZone] in
            do {
                cgmManager.updateState { $0.apiZone = apiZone }

                let response = try await AuthenticationApi.login(cgmManager: cgmManager, username: username, password: password)

                try Task.checkCancellation()

                guard let tokenExpiration = response.tokenExpiration else {
                    throw EversenseError.invalidTokenExpiration
                }

                try cgmManager.keychain.setEversenseCredentials(credentials: Credentials(username: username, password: password))
                cgmManager.updateState {
                    $0.accessToken = response.accessToken
                    $0.accessTokenExpiration = tokenExpiration
                }

                await MainActor.run { [weak self] in
                    self?.isLoading = false
                    self?.nextStep()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.error = error.localizedDescription
                    self?.isLoading = false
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
