extension EversenseE3 {
    class GetVibrateModeResponse {
        let value: Bool?

        init(value: Bool?) {
            self.value = value
        }
    }

    class GetVibrateModePacket: BasePacket {
        typealias T = GetVibrateModeResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.vibrateMode)
        }

        func parseResponse(data: Data) throws -> GetVibrateModeResponse {
            guard data.count >= start + 1 else {
                logger.error("Vibrate mode response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetVibrateModeResponse(
                value: data[start] == 0 ? false : data[start] == 0x55 ? true : nil
            )
        }
    }
}
