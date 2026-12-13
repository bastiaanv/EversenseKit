struct EssentialLogsRequest: Codable {
    let EssentialLogs: [EssentialLogEntry]
    let TransmitterSNo: String
    let MD5Hash: String
}

struct EssentialLogEntry: Codable {
    let EssentialLog: String
    let FWVersion: String
    let TransmitterId: String?
    let Timestamp: String?
    let CurrentGlucoseDateTime: String?
    let CurrentGlucoseValue: Int?
    let SensorId: String?
}

struct AlgorithmLogsRequest: Codable {
    let AlgorithmLogs: [AlgorithmLogEntry]
    let TransmitterSNo: String
    let MD5Hash: String
}

struct AlgorithmLogEntry: Codable {
    let AlgoLogs: String
    let FWVersion: String
    let TransmitterId: String?
    let Timestamp: String?
    let CurrentGlucoseDateTime: String?
    let CurrentGlucoseValue: Int?
    let SensorId: String?
}

struct BatteryLogsRequest: Codable {
    let BatteryLogs: [BatteryLogEntry]
    let TransmitterSNo: String
    let MD5Hash: String
}

struct BatteryLogEntry: Codable {
    let BatteryLogs: String
    let FWVersion: String
    let TransmitterId: String?
    let Timestamp: String?
    let CurrentGlucoseDateTime: String?
    let CurrentGlucoseValue: Int?
    let SensorId: String?
}