/// Tolerant decoder for the ECMS response envelope:
/// `{ "Data": <T>, "IsSuccess": true, "StatusCode": 200, "Message": null, "ErrorList": null, "ErrorCode": 0 }`
/// The exact envelope key casing is UNVERIFIED, so both the PascalCase and camelCase
/// spellings of the keys used here are accepted.
struct ECMSResponse<T: Decodable>: Decodable {
    let data: T?
    let isSuccess: Bool?

    private enum DataKeys: String, CodingKey {
        case pascal = "Data"
        case camel = "data"
    }

    private enum SuccessKeys: String, CodingKey {
        case pascal = "IsSuccess"
        case camel = "isSuccess"
    }

    init(from decoder: Decoder) throws {
        let dataContainer = try decoder.container(keyedBy: DataKeys.self)
        if let data = try dataContainer.decodeIfPresent(T.self, forKey: .pascal) {
            self.data = data
        } else {
            self.data = try dataContainer.decodeIfPresent(T.self, forKey: .camel)
        }

        let successContainer = try decoder.container(keyedBy: SuccessKeys.self)
        if let isSuccess = try successContainer.decodeIfPresent(Bool.self, forKey: .pascal) {
            self.isSuccess = isSuccess
        } else {
            self.isSuccess = try successContainer.decodeIfPresent(Bool.self, forKey: .camel)
        }
    }
}