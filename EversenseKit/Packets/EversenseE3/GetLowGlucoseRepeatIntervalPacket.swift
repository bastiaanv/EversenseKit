extension EversenseE3 {
    class GetLowGlucoseRepeatIntervalResponse {
        let interval: TimeInterval

        init(interval: TimeInterval) {
            self.interval = interval
        }
    }

    class GetLowGlucoseRepeatIntervalPacket: BasePacket {
        typealias T = GetLowGlucoseRepeatIntervalResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.lowGlucoseAlarmRepeatIntervalDay)
        }

        func parseResponse(data: Data) -> GetLowGlucoseRepeatIntervalResponse {
            guard data.count >= start + 1 else {
                logger.error("Low glucose repeat interval response too short - count: \(data.count)")
                return GetLowGlucoseRepeatIntervalResponse(interval: .minutes(0))
            }

            return GetLowGlucoseRepeatIntervalResponse(
                interval: TimeInterval(minutes: Double(data[start]))
            )
        }
    }
}
