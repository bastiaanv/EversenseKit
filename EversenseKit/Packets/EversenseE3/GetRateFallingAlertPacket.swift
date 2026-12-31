extension EversenseE3 {
    class GetRateFallingAlertResponse {
        let value: Bool

        init(value: Bool) {
            self.value = value
        }
    }

    class GetRateFallingAlertPacket: BasePacket {
        typealias T = GetRateFallingAlertResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.rateFallingAlert)
        }

        func parseResponse(data: Data) throws -> GetRateFallingAlertResponse {
            guard data.count >= start + 1 else {
                logger.error("Rate falling alert response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetRateFallingAlertResponse(
                value: data[start] == 0x55
            )
        }
    }
}
