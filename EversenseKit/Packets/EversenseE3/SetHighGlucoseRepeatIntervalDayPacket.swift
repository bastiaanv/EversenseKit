extension EversenseE3 {
    class SetHighGlucoseRepeatIntervalDayPacket: BasePacket {
        typealias T = SetHighGlucoseRepeatIntervalResponse

        var responseType: UInt8 {
            PacketIds.writeSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        let interval: TimeInterval
        init(interval: TimeInterval) {
            self.interval = interval
        }

        func getRequestData() -> Data {
            // UInt8(interval.minutes) traps outside 0...255 or on NaN; clamp instead.
            let minutes = interval.minutes
            return CommandOperations.writeSingleByteSerialFlashRegister(
                memoryAddress: FlashMemory.highGlucoseAlarmRepeatIntervalDay,
                data: Data([UInt8(minutes.isFinite ? min(max(minutes, 0), 255) : 0)])
            )
        }

        func parseResponse(data _: Data) -> EversenseE3.SetHighGlucoseRepeatIntervalResponse {
            SetHighGlucoseRepeatIntervalResponse()
        }
    }
}
