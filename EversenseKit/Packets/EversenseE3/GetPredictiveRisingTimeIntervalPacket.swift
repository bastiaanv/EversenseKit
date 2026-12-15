extension EversenseE3 {
    class GetPredictiveRisingTimeIntervalResponse {
        let value: TimeInterval

        init(value: TimeInterval) {
            self.value = value
        }
    }

    class GetPredictiveRisingTimeIntervalPacket: BasePacket {
        typealias T = GetPredictiveRisingTimeIntervalResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.predictiveRisingTime)
        }

        func parseResponse(data: Data) -> GetPredictiveRisingTimeIntervalResponse {
            guard data.count >= start + 1 else {
                logger.error("Predictive rising time interval response too short - count: \(data.count)")
                return GetPredictiveRisingTimeIntervalResponse(value: .minutes(0))
            }

            return GetPredictiveRisingTimeIntervalResponse(
                value: .minutes(Double(data[start]))
            )
        }
    }
}
