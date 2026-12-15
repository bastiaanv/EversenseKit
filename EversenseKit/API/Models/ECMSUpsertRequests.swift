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
