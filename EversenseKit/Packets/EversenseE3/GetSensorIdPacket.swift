extension EversenseE3 {
    class GetSensorIdResponse {
        let sensorId: Data

        init(sensorId: Data) {
            self.sensorId = sensorId
        }
    }

    class GetSensorIdPacket: BasePacket {
        typealias T = GetSensorIdResponse

        var responseType: UInt8 {
            PacketIds.readFourByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readFourByteSerialFlashRegister(memoryAddress: FlashMemory.linkedSensorId)
        }

        func parseResponse(data: Data) throws -> GetSensorIdResponse {
            guard data.count >= start + 4 else {
                logger.error("Sensor ID response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetSensorIdResponse(
                sensorId: Data(data.subdata(in: start ..< start + 4))
            )
        }
    }
}
