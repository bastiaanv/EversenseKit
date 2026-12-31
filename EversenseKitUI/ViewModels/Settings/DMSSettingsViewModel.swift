@MainActor
class DMSSettingsViewModel: ObservableObject {
    @Published var enabled: Bool = false {
        didSet {
            checkDirtyState()
            if enabled != oldValue {
                updateFollowers()
            }
        }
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
    @Published var saveError: String = ""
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
        cgmManager.addStateObserver(state: self, queue: DispatchQueue.main)
    }

    deinit {
        followersTask?.cancel()
        cgmManager.removeStateObserver(state: self)
    }

    func updateFollowers() {
        followersTask?.cancel()

        guard enabled else {
            error = ""
            return
        }

        followersTask = Task { [weak self, cgmManager] in
            do {
                let result = try await DMSApi.updateFollowers(cgmManager: cgmManager)
                guard !Task.isCancelled else {
                    return
                }

                self?.error = ""
                self?.eversenseNowUsers = result
            } catch {
                guard !Task.isCancelled else {
                    return
                }

                self?.error = error.localizedDescription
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
            try cgmManager.keychain.setEversenseCredentials(credentials: Credentials(username: username, password: password))
        } catch {
            saveError = "Failed to save credentials: \(error.localizedDescription)"
            return
        }
        saveError = ""

        cgmManager.updateState {
            $0.shouldUploadToEversenseDMS = enabled
            $0.apiZone = apiZone
            $0.uploadBatchSize = batchSize
            $0.accessToken = nil
            $0.accessTokenExpiration = nil
        }

        updateFollowers()
    }

    private func checkDirtyState() {
        let credentials = cgmManager.keychain.getEversenseCredentials()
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
            let credentials = self.cgmManager.keychain.getEversenseCredentials()
            self.enabled = state.shouldUploadToEversenseDMS
            self.username = credentials?.username ?? ""
            self.password = credentials?.password ?? ""
            self.batchSize = state.uploadBatchSize
            self.apiZone = state.apiZone
            self.checkDirtyState()
        }
    }
}
