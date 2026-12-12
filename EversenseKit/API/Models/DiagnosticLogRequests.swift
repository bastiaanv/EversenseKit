// Request bodies for the ECMS diagnostic log endpoints (US only; OUS keeps the legacy
// bare-array bodies built from UploadEssentailLogRequest/UploadAlgorihmLogRequest/
// UploadBatteryLogRequest). Wrapper and required-item schema live-verified against US
// production via validation errors; the MD5Hash recipe is NOT verified (see DMSApi).

/// POST api/v1/DiagnosticLog/PostEssentialLogs body (ECMS, US only).
struct EssentialLogsRequest: Codable {
    let EssentialLogs: [EssentialLogEntry]
    let TransmitterSNo: String
    let MD5Hash: String
}

/// Essential log item. `EssentialLog` (singular) and `FWVersion` are required by the
/// server; the remaining fields are accepted but optional.
struct EssentialLogEntry: Codable {
    let EssentialLog: String
    let FWVersion: String
    let TransmitterId: String?
    let Timestamp: String?
    let CurrentGlucoseDateTime: String?
    let CurrentGlucoseValue: Int?
    let SensorId: String?
}

/// POST api/v1/DiagnosticLog/PostAlgorithmLogs body (ECMS, US only).
struct AlgorithmLogsRequest: Codable {
    let AlgorithmLogs: [AlgorithmLogEntry]
    let TransmitterSNo: String
    let MD5Hash: String
}

/// Algorithm log item. `AlgoLogs` and `FWVersion` are required by the server; the
/// remaining fields are accepted but optional.
struct AlgorithmLogEntry: Codable {
    let AlgoLogs: String
    let FWVersion: String
    let TransmitterId: String?
    let Timestamp: String?
    let CurrentGlucoseDateTime: String?
    let CurrentGlucoseValue: Int?
    let SensorId: String?
}

/// POST api/v1/DiagnosticLog/PostBatteryLogs body (ECMS, US only).
struct BatteryLogsRequest: Codable {
    let BatteryLogs: [BatteryLogEntry]
    let TransmitterSNo: String
    let MD5Hash: String
}

/// Battery log item. `BatteryLogs` and `FWVersion` are required by the server; the
/// remaining fields are accepted but optional.
struct BatteryLogEntry: Codable {
    let BatteryLogs: String
    let FWVersion: String
    let TransmitterId: String?
    let Timestamp: String?
    let CurrentGlucoseDateTime: String?
    let CurrentGlucoseValue: Int?
    let SensorId: String?
}
