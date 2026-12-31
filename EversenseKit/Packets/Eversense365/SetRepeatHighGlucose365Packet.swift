extension Eversense365 {
    class SetRepeatHighGlucoseResponse {}

    class SetRepeatHighGlucosePacket: BasePacket {
        typealias T = SetRepeatHighGlucoseResponse

        var responseType: UInt8 {
            PacketIds.WriteResponseId.rawValue
        }

        var responseId: UInt8? {
            WriteIds.HighGlucoseAlarmRepeat.rawValue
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
                WriteIds.HighGlucoseAlarmRepeat.rawValue,
                UInt8(minutes.isFinite ? min(max(minutes, 0), 255) : 0)
            ])
        }

        func parseResponse(data _: Data) -> SetRepeatHighGlucoseResponse {
            SetRepeatHighGlucoseResponse()
        }
    }
}
