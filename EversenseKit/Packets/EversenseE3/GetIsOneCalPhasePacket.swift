extension EversenseE3 {
    class GetIsOneCalPhaseResponse {
        let value: Bool

        init(value: Bool) {
            self.value = value
        }
    }

    class GetIsOneCalPhasePacket: BasePacket {
        typealias T = GetIsOneCalPhaseResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.isOneCalPhase)
        }

        func parseResponse(data: Data) throws -> GetIsOneCalPhaseResponse {
            guard data.count >= start + 1 else {
                logger.error("Is-one-cal-phase response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetIsOneCalPhaseResponse(
                value: data[start] == 0x55
            )
        }
    }
}
