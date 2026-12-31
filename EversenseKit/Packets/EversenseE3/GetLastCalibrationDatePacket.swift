extension EversenseE3 {
    class GetLastCalibrationDateResponse {
        let date: DateComponents

        init(date: DateComponents) {
            self.date = date
        }
    }

    class GetLastCalibrationDatePacket: BasePacket {
        typealias T = GetLastCalibrationDateResponse

        var responseType: UInt8 {
            PacketIds.readTwoByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readTwoByteSerialFlashRegister(memoryAddress: FlashMemory.mostRecentCalibrationDate)
        }

        func parseResponse(data: Data) throws -> GetLastCalibrationDateResponse {
            guard data.count >= start + 2 else {
                logger.error("Last calibration date response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetLastCalibrationDateResponse(
                date: BinaryOperations.toDateComponents(data: data, start: start)
            )
        }
    }
}
