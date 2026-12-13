import Foundation

struct UploadGlucoseDataRequest: Codable {
    let GlucoseData: [GlucoseDataEntry]
    let TransmitterSNo: String
    let MD5Hash: String

    struct GlucoseDataEntry: Codable {
        let EventDate: String
        let GlucoseValue: Int
        let SensorId: String
    }
}

struct UploadCalibrationDataRequest: Codable {
    let CalibrationData: [CalibrationDataEntry]
    let MD5Hash: String

    struct CalibrationDataEntry: Codable {
        let EventDate: String
        let GlucoseValue: Int
        let EventTypeId: Int
    }
}

struct UploadAlertRequest: Codable {
    let AlertData: [AlertEntry]
    let MD5Hash: String

    struct AlertEntry: Codable {
        let AlertName: String
        let DateTime: String
        let AlertNumber: Int
        let GlucoseValue: Int
    }
}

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