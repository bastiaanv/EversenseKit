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

/// Peer object returned by the ECMS NowApp endpoints (Eversense 365 app v8.4.0 US build).
/// Field names are lowerCamelCase; only the fields the UI needs are decoded.
struct NowUser: Codable {
    let email: String
    let firstName: String?
    let lastName: String?
    let nickname: String?
    let userName: String?

    /// Display name for the UI. Precedence: full name (firstName + lastName), then
    /// nickname, then userName, then email as a defensive last resort.
    var referenceName: String {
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
        return email
    }
}

/// Body for PUT api/v1/NowApp/Invite. Shape verified against the Eversense 365 app
/// (v8.4.0 US build).
struct NowAppInviteRequest: Encodable {
    let inviteNowSubscribersUser: InviteNowSubscribersUser

    struct InviteNowSubscribersUser: Encodable {
        let langCode: String
        let referenceName: String
        let senderEmail: String
    }
}

/// Body for PUT api/v1/NowApp/UpdateStatus. Shape verified against the Eversense 365
/// app (v8.4.0 US build). Removing a peer uses status = 2.
struct NowAppUpdateStatusRequest: Encodable {
    let status: Int
    let followerEmail: String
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
