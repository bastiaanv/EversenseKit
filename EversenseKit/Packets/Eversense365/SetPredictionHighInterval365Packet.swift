extension Eversense365 {
    class SetPredictionHighIntervalResponse {}

    class SetPredictionHighIntervalPacket: BasePacket {
        typealias T = SetPredictionHighIntervalResponse

        var responseType: UInt8 {
            PacketIds.WriteResponseId.rawValue
        }

        var responseId: UInt8? {
            WriteIds.PredictionHighTime.rawValue
        }

        let value: UInt8
        init(time: TimeInterval) {
            // UInt8(time.minutes) traps outside 0...255 or on NaN; clamp instead.
            let minutes = time.minutes
            value = UInt8(minutes.isFinite ? min(max(minutes, 0), 255) : 0)
        }

        func getRequestData() -> Data {
            Data([PacketIds.WriteCommandId.rawValue, WriteIds.PredictionHighTime.rawValue, value])
        }

        func parseResponse(data _: Data) -> SetPredictionHighIntervalResponse {
            SetPredictionHighIntervalResponse()
        }
    }
}
