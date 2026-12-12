import Foundation

// Request bodies for the ECMS endpoints that replace the legacy PutDeviceEvents
// byte-packet upload. TODO: the exact JSON shapes are UNVERIFIED against the ECMS
// API; key names mirror the legacy byte-packet fields and the PascalCase conventions
// of the existing upload DTOs.

/// POST api/v1/GlucoseData/Post — glucose history.
/// The raw ADC and accelerometer fields of the legacy sg byte packet are omitted:
/// iOS does not receive raw data from the sensor (see buildSgBytes).
struct UploadGlucoseDataRequest: Encodable {
    let GlucoseDataList: [GlucoseDataEntry]

    struct GlucoseDataEntry: Encodable {
        let RecordNumber: Int
        let GlucoseDateTime: String
        let GlucoseValue: Int
        let SensorId: String
    }
}

/// POST api/v1/CalibrationData/Post — calibrations.
/// The padding and custom-flag bytes of the legacy mg byte packet are omitted: they
/// carry no data available on iOS.
struct UploadCalibrationDataRequest: Encodable {
    let CalibrationDataList: [CalibrationDataEntry]

    struct CalibrationDataEntry: Encodable {
        let RecordNumber: Int
        let GlucoseDateTime: String
        let GlucoseValue: Int
    }
}

/// POST api/v1/Alert/Post — alerts. AlertCode is the legacy DMS alarm code
/// (Alarm.dmsCode), the same value the alert byte packet carried.
struct UploadAlertRequest: Encodable {
    let AlertList: [AlertEntry]

    struct AlertEntry: Encodable {
        let RecordNumber: Int
        let AlertDateTime: String
        let GlucoseValue: Int
        let AlertCode: Int
    }
}

/// PUT api/v1/TransmitterInfo/Upsert — transmitter identification. Device fields are
/// kept from the legacy UploadDeviceEventRequest; FWVersion is the transmitter
/// firmware version (same key name as the diagnostic DTOs).
struct UploadTransmitterInfoRequest: Encodable {
    let deviceType: String
    let deviceName: String
    let deviceID: String
    let FWVersion: String
}

/// PUT api/v1/SensorInfo/Upsert — sensor identification. SensorId is base64-encoded
/// like the diagnostic DTOs; AlgorithmVersion describes the sensor algorithm
/// (legacy algorithmVersion field of UploadDeviceEventRequest).
struct UploadSensorInfoRequest: Encodable {
    let SensorId: String
    let AlgorithmVersion: String
}