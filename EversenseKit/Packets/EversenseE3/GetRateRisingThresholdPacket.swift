extension EversenseE3 {
    class GetRateRisingThresholdResponse {
        let value: Double

        init(value: Double) {
            self.value = value
        }
    }

    class GetRateRisingThresholdPacket: BasePacket {
        typealias T = GetRateRisingThresholdResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.rateRisingThreshold)
        }

        func parseResponse(data: Data) throws -> GetRateRisingThresholdResponse {
            guard data.count >= start + 1 else {
                logger.error("Rate rising threshold response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetRateRisingThresholdResponse(
                value: Double(data[start]) / 10
            )
        }
    }
}
