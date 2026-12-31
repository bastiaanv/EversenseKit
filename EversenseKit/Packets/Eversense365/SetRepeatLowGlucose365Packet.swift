extension Eversense365 {
    class SetRepeatLowGlucoseResponse {}

    class SetRepeatLowGlucosePacket: BasePacket {
        typealias T = SetRepeatLowGlucoseResponse

        var responseType: UInt8 {
            PacketIds.WriteResponseId.rawValue
        }

        var responseId: UInt8? {
            WriteIds.LowGlucoseAlarmRepeat.rawValue
        }

        let interval: TimeInterval
        init(interval: TimeInterval) {
            self.interval = interval
        }

        func getRequestData() -> Data {
            // UInt8(interval.minutes) traps outside 0...255 or on NaN; clamp instead.
            let minutes = interval.minutes
            return Data([
                PacketIds.WriteCommandId.rawValue,
                WriteIds.LowGlucoseAlarmRepeat.rawValue,
                UInt8(minutes.isFinite ? min(max(minutes, 0), 255) : 0)
            ])
        }

        func parseResponse(data _: Data) -> SetRepeatLowGlucoseResponse {
            SetRepeatLowGlucoseResponse()
        }
    }
}
