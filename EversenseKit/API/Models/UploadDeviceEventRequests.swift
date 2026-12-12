import Foundation

// Request bodies for the ECMS endpoints used by the US zone (see EversenseApiZone.ecmsUrl).
// Wrapper keys are live-verified against US production; item schemas are gated behind MD5
// hash validation and remain UNVERIFIED (see the MD5Hash TODO in DMSApi). Date fields are
// "yyyy-MM-dd'T'HH:mm:ss" GMT strings, matching DMSApi.dateFormatter, the repo-wide DTO
// date convention.

/// POST api/v1/GlucoseData/Post — glucose history.
/// The raw ADC and accelerometer fields of the legacy sg byte packet are omitted:
/// iOS does not receive raw data from the sensor (see buildSgBytes).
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

/// POST api/v1/CalibrationData/Post — calibrations.
/// The padding and custom-flag bytes of the legacy mg byte packet are omitted: they
/// carry no data available on iOS. EventTypeId must be 3 (GlucoseManual) or 10
/// (Calibration); CalibrationEvent carries no manual-vs-automatic distinction, so
/// callers send 10.
struct UploadCalibrationDataRequest: Codable {
    let CalibrationData: [CalibrationDataEntry]
    let MD5Hash: String

    struct CalibrationDataEntry: Codable {
        let EventDate: String
        let GlucoseValue: Int
        let EventTypeId: Int
    }
}

/// POST api/v1/Alert/Post — alerts. AlertNumber is the DMS alarm code (Alarm.dmsCode,
/// a UInt8 in 0...13 with 255 for unknown); AlertName is the alarm's localized title,
/// the only name the alarm model exposes.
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

/// PUT api/v1/TransmitterInfo/Upsert — transmitter identification. The server 500s on
/// empty items, so the item schema is UNVERIFIED; the previous best-guess fields are
/// kept inside the verified wrapper key.
struct UploadTransmitterInfoRequest: Codable {
    let TransmitterInfoData: [TransmitterInfoEntry]

    struct TransmitterInfoEntry: Codable {
        let deviceType: String
        let deviceName: String
        let deviceID: String
        let FWVersion: String
    }
}

/// PUT api/v1/SensorInfo/Upsert — sensor identification. SensorId is base64-encoded
/// like the diagnostic DTOs; AlgorithmVersion describes the sensor algorithm (legacy
/// algorithmVersion field of UploadDeviceEventRequest). Item schema UNVERIFIED (the
/// server 500s on empty items); fields kept from the previous best guess.
struct UploadSensorInfoRequest: Codable {
    let SensorInfoData: [SensorInfoEntry]

    struct SensorInfoEntry: Codable {
        let SensorId: String
        let AlgorithmVersion: String
    }
}

/// PUT api/v1/App/Upsert — US only. Wraps the legacy app-values DTO in the live-verified
/// AppData key; the item schema is UNVERIFIED (the server 500s on empty items). OUS keeps
/// sending the bare UploadAppValuesRequest body.
struct UploadAppDataRequest: Codable {
    let AppData: [UploadAppValuesRequest]
}

/// PUT api/v1/CurrentGlucoseValues/Upsert — US only. Same treatment as AppData; OUS
/// keeps sending the bare UploadCurrentGlucoseRequest body.
struct UploadCurrentGlucoseValuesRequest: Codable {
    let CurrentGlucoseValuesData: [UploadCurrentGlucoseRequest]
}
