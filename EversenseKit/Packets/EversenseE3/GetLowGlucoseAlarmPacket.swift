extension EversenseE3 {
    class GetLowGlucoseAlarmResponse {
        let valueInMgDl: UInt16

        init(valueInMgDl: UInt16) {
            self.valueInMgDl = valueInMgDl
        }
    }

    class GetLowGlucoseAlarmPacket: BasePacket {
        typealias T = GetLowGlucoseAlarmResponse

        var responseType: UInt8 {
            PacketIds.readTwoByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readTwoByteSerialFlashRegister(memoryAddress: FlashMemory.lowGlucoseAlarmThreshold)
        }

        func parseResponse(data: Data) throws -> GetLowGlucoseAlarmResponse {
            guard data.count >= start + 2 else {
                logger.error("Low glucose alarm response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetLowGlucoseAlarmResponse(
                valueInMgDl: UInt16(data[start]) | (UInt16(data[start + 1]) << 8)
            )
        }
    }
}
