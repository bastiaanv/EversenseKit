extension EversenseE3 {
    class SetPredictionHighTimeResponse {}

    class SetPredictionHighTimePacket: BasePacket {
        typealias T = SetPredictionHighTimeResponse

        var responseType: UInt8 {
            PacketIds.writeSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        let value: UInt8
        init(time: TimeInterval) {
            // UInt8(time.minutes) traps outside 0...255 or on NaN; clamp instead.
            let minutes = time.minutes
            value = UInt8(minutes.isFinite ? min(max(minutes, 0), 255) : 0)
        }

        func getRequestData() -> Data {
            CommandOperations.writeSingleByteSerialFlashRegister(
                memoryAddress: FlashMemory.predictiveRisingTime,
                data: Data([value])
            )
        }

        func parseResponse(data _: Data) -> SetPredictionHighTimeResponse {
            SetPredictionHighTimeResponse()
        }
    }
}
