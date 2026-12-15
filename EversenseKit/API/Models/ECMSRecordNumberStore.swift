import Foundation

// Transmitter-keyed monotonic record numbers for ECMS payloads lacking device record indexes; advanced only after a successful upload so failed batches retry with the same numbers.
enum ECMSRecordNumberStore {
    enum LogType: String {
        case glucose
        case calibration
        case essential
    }

    static func nextRecordNumber(transmitterId: String, logType: LogType) -> Int {
        currentRecordNumber(transmitterId: transmitterId, logType: logType) + 1
    }

    static func commitRecordNumber(transmitterId: String, logType: LogType, lastUsed: Int) {
        guard lastUsed > currentRecordNumber(transmitterId: transmitterId, logType: logType) else {
            return
        }

        UserDefaults.standard.set(lastUsed, forKey: key(transmitterId: transmitterId, logType: logType))
    }

    private static func currentRecordNumber(transmitterId: String, logType: LogType) -> Int {
        UserDefaults.standard.integer(forKey: key(transmitterId: transmitterId, logType: logType))
    }

    private static func key(transmitterId: String, logType: LogType) -> String {
        "ecmsRecordNumber.\(transmitterId).\(logType.rawValue)"
    }
}