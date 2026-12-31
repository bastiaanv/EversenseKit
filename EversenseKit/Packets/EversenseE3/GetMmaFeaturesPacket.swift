extension EversenseE3 {
    class GetMmaFeaturesResponse {
        let value: UInt8

        init(value: UInt8) {
            self.value = value
        }
    }

    class GetMmaFeaturesPacket: BasePacket {
        typealias T = GetMmaFeaturesResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.mmaFeatures)
        }

        func parseResponse(data: Data) throws -> GetMmaFeaturesResponse {
            guard data.count >= start + 1 else {
                logger.error("MMA features response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetMmaFeaturesResponse(
                value: data[start]
            )
        }
    }
}
