@MainActor
class DMSSettingsViewModel: ObservableObject {
    @Published var enabled: Bool = false {
        didSet { checkDirtyState() }
    }

    @Published var username: String = "" {
        didSet { checkDirtyState() }
    }

    @Published var password: String = "" {
        didSet { checkDirtyState() }
    }

    @Published var batchSize: Int = 1 {
        didSet { checkDirtyState() }
    }

    @Published var apiZone: EversenseApiZone = .US {
        didSet { checkDirtyState() }
    }

    @Published var eversenseNowUsers: [NowFollowerUI] = []

    @Published var isDirty: Bool = false
    @Published var error: String = ""
    @Published var isLoading: Bool = false
    @Published var removeConfirmationSheet: Bool = false
    @Published var inviteNowSheet: Bool = false {
        didSet { updateFollowers() }
    }

    @Published var followerToBeRemoved: NowFollowerUI? = nil

    let batchSizeOptions: [Int] = [1, 3, 6, 12]

    let inviteNowViewModel: InviteNowViewModel
    private let cgmManager: EversenseCGMManager
    private var followersTask: Task<Void, Never>?
    init(cgmManager: EversenseCGMManager, inviteNowViewModel: InviteNowViewModel) {
        self.cgmManager = cgmManager
        self.inviteNowViewModel = inviteNowViewModel

        stateDidUpdate(cgmManager.state)
        updateFollowers()
        cgmManager.addStateObserver(state: self, queue: DispatchQueue.main)
    }

    deinit {
        followersTask?.cancel()
        cgmManager.removeStateObserver(state: self)
    }

    func updateFollowers() {
        followersTask?.cancel()
        followersTask = Task { [weak self] in
            guard let self else {
                return
            }

            do {
                let result = try await DMSApi.updateFollowers(cgmManager: cgmManager)
                await MainActor.run {
                    self.error = ""
                    self.eversenseNowUsers = result
                }
            } catch {
                await MainActor.run {
                    // A failed fetch must not look like "no followers".
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func confirmRemoveFollower(follower: NowFollowerUI) {
        followerToBeRemoved = follower
        removeConfirmationSheet = true
    }

    func testCredentials() {
        isLoading = true

        Task {
            do {
                _ = try await AuthenticationApi.login(cgmManager: cgmManager, username: username, password: password)
                await MainActor.run {
                    self.error = ""
                    self.isLoading = false
                }
            } catch {
                await MainActor.run {
                    self.error = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }

    func removeFollower() {
        guard let follower = followerToBeRemoved else {
            return
        }

        followerToBeRemoved = nil

        Task {
            do {
                try await DMSApi.removeFollower(cgmManager: cgmManager, email: follower.FollowerEmail)
                let result = try await DMSApi.updateFollowers(cgmManager: cgmManager)

                await MainActor.run {
                    self.error = ""
                    self.eversenseNowUsers = result
                }
            } catch {
                await MainActor.run {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func save() {
        do {
            // Merge-write: the new account credentials replace the stored ones
            // and the cached token is invalidated; the device key pair and
            // certificate survive a settings save.
            try cgmManager.keychain.updateEversenseCredentials { stored in
                stored.username = username
                stored.password = password
                stored.accessToken = nil
                stored.accessTokenExpiration = nil
            }
        } catch {
            // Surface the failure: the settings below would otherwise persist
            // while the credentials never made it into the keychain.
            self.error = "Failed to save credentials: \(error.localizedDescription)"
            return
        }

        cgmManager.updateState {
            $0.shouldUploadToEversenseDMS = enabled
            $0.apiZone = apiZone
            $0.uploadBatchSize = batchSize
        }

        updateFollowers()
    }

    private func checkDirtyState() {
        let credentials = cgmManager.storedCredentials
        isDirty = (
            cgmManager.state.shouldUploadToEversenseDMS != enabled ||
                credentials?.username != username ||
                credentials?.password != password ||
                cgmManager.state.uploadBatchSize != batchSize ||
                cgmManager.state.apiZone != apiZone
        )
    }
}

extension DMSSettingsViewModel: StateObserver {
    nonisolated func stateDidUpdate(_ state: EversenseCGMState) {
        Task { @MainActor in
            let credentials = self.cgmManager.storedCredentials
            self.enabled = state.shouldUploadToEversenseDMS
            self.username = credentials?.username ?? ""
            self.password = credentials?.password ?? ""
            self.batchSize = state.uploadBatchSize
            self.apiZone = state.apiZone
            self.checkDirtyState()
        }
    }
}
