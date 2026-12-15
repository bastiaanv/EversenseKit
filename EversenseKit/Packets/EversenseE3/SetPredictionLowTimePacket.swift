extension EversenseE3 {
    class SetPredictionLowTimeResponse {}

    class SetPredictionLowTimePacket: BasePacket {
        typealias T = SetPredictionLowTimeResponse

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
                memoryAddress: FlashMemory.predictiveFallingTime,
                data: Data([value])
            )
        }

        func parseResponse(data _: Data) -> SetPredictionLowTimeResponse {
            SetPredictionLowTimeResponse()
        }
    }
}
