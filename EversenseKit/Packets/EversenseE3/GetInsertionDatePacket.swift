extension EversenseE3 {
    class GetInsertionDateResponse {
        let insertionDate: DateComponents

        init(insertionDate: DateComponents) {
            self.insertionDate = insertionDate
        }
    }

    class GetInsertionDatePacket: BasePacket {
        typealias T = GetInsertionDateResponse

        var responseType: UInt8 {
            PacketIds.readTwoByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readTwoByteSerialFlashRegister(memoryAddress: FlashMemory.sensorInsertionDate)
        }

        func parseResponse(data: Data) -> EversenseE3.GetInsertionDateResponse {
            guard data.count >= start + 2 else {
                logger.error("Insertion date response too short - count: \(data.count)")
                return GetInsertionDateResponse(insertionDate: DateComponents())
            }

            return GetInsertionDateResponse(
                insertionDate: BinaryOperations.toDateComponents(data: data, start: start)
            )
        }
    }
}
