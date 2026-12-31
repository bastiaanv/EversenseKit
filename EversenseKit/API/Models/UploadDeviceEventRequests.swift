import Foundation

struct UploadAppDataRequest: Codable {
    let AppData: [UploadAppValuesRequest]
}

struct UploadCurrentGlucoseValuesRequest: Codable {
    let CurrentGlucoseValuesData: [UploadCurrentGlucoseRequest]
}
