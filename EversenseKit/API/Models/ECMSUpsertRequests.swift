import Foundation

struct ECMSAppUpsertRequest: Codable {
    let appData: AppData

    struct AppData: Codable {
        let appName: String
        let appOSVersion: String
        let appOs: String
        let appReserveField1: String
        let appVersion: String
        let deviceType: String
        let isActive: Bool
    }
}

struct ECMSCurrentGlucoseValuesUpsertRequest: Codable {
    let currentGlucoseValuesData: CurrentGlucoseValuesData

    struct CurrentGlucoseValuesData: Codable {
        let currentGlucose: Int
        let cgTime: String
        let glucoseTrend: Int
        let signalStrength: Int
        let batteryStrength: Int
        let unit: Int
        let isTransmitterConnected: Bool
    }
}

struct ECMSTransmitterInfoUpsertRequest: Codable {
    let transmitterInfoData: TransmitterInfoData

    struct TransmitterInfoData: Codable {
        let algorithmParameterFormatVersion: Int
        let currentCalibrationPhase: String
        let isActive: Bool
        let lastFaultCritical: String
        let samplingInterval: Int
        let startCalibrationPhaseDt: String
        let transmitterAddress: String
        let transmitterModelNo: String
        let transmitterName: String
        let transmitterOperationStartDate: String?
        let transmitterSNo: String
        let transmitterVersionExtnNo: String
        let transmitterVersionNo: String
    }
}

struct ECMSSensorInfoUpsertRequest: Codable {
    let sensorInfoData: SensorInfoData

    struct SensorInfoData: Codable {
        let linkedSensorId: String
        let isActive: Bool
        let sensorSNo: String
        let insertionDateTime: String
        let unlinkedSensorId: String
        let timeZoneInfo: String
    }
}
