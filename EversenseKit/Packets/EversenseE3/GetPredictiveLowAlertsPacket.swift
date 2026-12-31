extension EversenseE3 {
    class GetPredictiveLowAlertsResponse {
        let value: Bool

        init(value: Bool) {
            self.value = value
        }
    }

    class GetPredictiveLowAlertsPacket: BasePacket {
        typealias T = GetPredictiveLowAlertsResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.predictiveLowAlert)
        }

        func parseResponse(data: Data) throws -> GetPredictiveLowAlertsResponse {
            guard data.count >= start + 1 else {
                logger.error("Predictive low alerts response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetPredictiveLowAlertsResponse(
                value: data[start] == 0x55
            )
        }
    }
}
