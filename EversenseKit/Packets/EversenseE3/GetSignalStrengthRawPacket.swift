extension EversenseE3 {
    class GetSignalStrengthRawResponse {
        let signalStrength: SignalStrength
        let rawValue: UInt16

        init(signalStrength: SignalStrength, rawValue: UInt16) {
            self.signalStrength = signalStrength
            self.rawValue = rawValue
        }
    }

    class GetSignalStrengthRawPacket: BasePacket {
        typealias T = GetSignalStrengthRawResponse

        var responseType: UInt8 {
            PacketIds.readTwoByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readTwoByteSerialFlashRegister(memoryAddress: FlashMemory.sensorFieldCurrentRaw)
        }

        func parseResponse(data: Data) -> GetSignalStrengthRawResponse {
            guard data.count >= start + 2 else {
                logger.error("Signal strength response too short - count: \(data.count)")
                return Self.failedResponse
            }

            let value = UInt16(data[start]) | (UInt16(data[start + 1]) << 8)
            var signalStrength = SignalStrength.NoSignal
            if value >= SignalStrength.Excellent.threshold {
                signalStrength = SignalStrength.Excellent
            } else if value >= SignalStrength.Good.threshold {
                signalStrength = SignalStrength.Good
            } else if value >= SignalStrength.Low.threshold {
                signalStrength = SignalStrength.Low
            } else if value >= SignalStrength.VeryLow.threshold {
                signalStrength = SignalStrength.VeryLow
            } else if value >= SignalStrength.Poor.threshold {
                signalStrength = SignalStrength.Poor
            }

            return GetSignalStrengthRawResponse(signalStrength: signalStrength, rawValue: value)
        }

        /// Empty result for a truncated/corrupted response.
        private static let failedResponse = GetSignalStrengthRawResponse(signalStrength: .NoSignal, rawValue: 0)
    }
}
