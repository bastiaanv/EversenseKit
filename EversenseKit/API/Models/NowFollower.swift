struct NowFollower: Codable {
    let FollowerEmail: String
    let ReferenceName: String
    let Status: Int
}

struct NowFollowerUI: Identifiable {
    var id = UUID()
    let FollowerEmail: String
    let ReferenceName: String
    let isPending: Bool
}

/// Peer object returned by the ECMS NowApp endpoints. Field names are lowerCamelCase,
/// live-verified against US production; fields the UI does not use are not decoded.
struct NowUser: Codable {
    let followerEmail: String
    let status: Int
    let firstName: String?
    let lastName: String?
    let userName: String?
    let nickname: String?
    let profilePic: String?
    let invitationDate: String?
    let acceptedDate: String?
    let removedDate: String?
    let otherInfo: String?

    /// Server-provided display name (JSON key `referenceName`). Stored under a distinct
    /// name because `referenceName` below is the UI-facing computed property.
    let serverReferenceName: String?

    private enum CodingKeys: String, CodingKey {
        case followerEmail, status, firstName, lastName, userName, nickname
        case profilePic, invitationDate, acceptedDate, removedDate, otherInfo
        case serverReferenceName = "referenceName"
    }

    /// Display name for the UI. Precedence: server-provided `referenceName` (a real
    /// server field) first, then full name (firstName + lastName), then nickname
    /// (absent server-side today; kept defensively), then userName, then followerEmail
    /// as a last resort.
    var referenceName: String {
        if let serverReferenceName, !serverReferenceName.isEmpty {
            return serverReferenceName
        }

        let fullName = [firstName, lastName]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        if !fullName.isEmpty {
            return fullName
        }
        if let nickname, !nickname.isEmpty {
            return nickname
        }
        if let userName, !userName.isEmpty {
            return userName
        }
        return followerEmail
    }
}

/// Body for PUT api/v1/NowApp/Invite. Live-verified against US production: a camelCase
/// body gets HTTP 500, the PascalCase casing below is required.
struct NowAppInviteRequest: Encodable {
    let InviteNowSubscribersUser: InviteNowSubscribersUser

    struct InviteNowSubscribersUser: Encodable {
        let LangCode: String
        let ReferenceName: String
        let SenderEmail: String
    }
}

/// Body for PUT api/v1/NowApp/UpdateStatus. Removing a peer uses Status = 2. The server
/// currently accepts any body (contract inconclusive); PascalCase is used for
/// consistency with Invite.
struct NowAppUpdateStatusRequest: Encodable {
    let Status: Int
    let FollowerEmail: String
}

/*
 {
     "UserID": 31582068,
     "FollowerID": "6d74b2bd-ad48-f111-ad11-0e0689900e23",
     "FollowerCode": "ebb0e5f8-9ac3-4ab6-a222-314787c31479",
     "FollowerEmail": "xxxxx@gmail.com",
     "ReferenceName": "Bastiaan Verhaar",
     "RemovedDate": "1970-01-01T00:00:00",
     "InvitationDate": "2026-05-05T18:10:50.847",
     "AcceptedDate": "1970-01-01T00:00:00",
     "OtherInfo": null,
     "FollowerUserId": 31596651,
     "Status": 1,
     "UserName": "xxxx@gmail.com",
     "FirstName": "Bastiaan",
     "LastName": "Verhaar",
     "ProfileImage": null,
     "CurrentGlucose": 0,
     "GlucoseTrend": 0,
     "CGTime": "0001-01-01T00:00:00",
     "Units": 0,
     "IsTransmitterConnected": null,
     "TxConnectionStatusTimestamp": null
   }
 */
