import Foundation

struct UploadTransmitterInfoRequest: Codable {
    let TransmitterInfoData: [TransmitterInfoEntry]

    struct TransmitterInfoEntry: Codable {
        let deviceType: String
        let deviceName: String
        let deviceID: String
        let FWVersion: String
    }
}

struct UploadSensorInfoRequest: Codable {
    let SensorInfoData: [SensorInfoEntry]

    struct SensorInfoEntry: Codable {
        let SensorId: String
        let AlgorithmVersion: String
    }
}

struct UploadAppDataRequest: Codable {
    let AppData: [UploadAppValuesRequest]
}

struct UploadCurrentGlucoseValuesRequest: Codable {
    let CurrentGlucoseValuesData: [UploadCurrentGlucoseRequest]
}
