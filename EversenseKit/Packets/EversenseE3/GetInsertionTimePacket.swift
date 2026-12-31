extension EversenseE3 {
    class GetInsertionTimeResponse {
        let insertionTime: DateComponents

        init(insertionTime: DateComponents) {
            self.insertionTime = insertionTime
        }
    }

    class GetInsertionTimePacket: BasePacket {
        typealias T = GetInsertionTimeResponse

        var responseType: UInt8 {
            PacketIds.readTwoByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readTwoByteSerialFlashRegister(memoryAddress: FlashMemory.sensorInsertionTime)
        }

        func parseResponse(data: Data) throws -> GetInsertionTimeResponse {
            guard data.count >= start + 2 else {
                logger.error("Insertion time response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetInsertionTimeResponse(
                insertionTime: BinaryOperations.toTimeComponents(data: data, start: start)
            )
        }
    }
}
