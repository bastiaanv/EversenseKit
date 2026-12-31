extension EversenseE3 {
    class GetCurrentCalibrationPhaseResponse {
        let phase: CalibrationPhase

        init(phase: CalibrationPhase) {
            self.phase = phase
        }
    }

    class GetCurrentCalibrationPhasePacket: BasePacket {
        typealias T = GetCurrentCalibrationPhaseResponse

        var responseType: UInt8 {
            PacketIds.readSingleByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            CommandOperations.readSingleByteSerialFlashRegister(memoryAddress: FlashMemory.currentCalibrationPhase)
        }

        func parseResponse(data: Data) throws -> GetCurrentCalibrationPhaseResponse {
            guard data.count >= start + 1 else {
                logger.error("Current calibration phase response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return GetCurrentCalibrationPhaseResponse(
                phase: CalibrationPhase(rawValue: data[start]) ?? .UNKNOWN
            )
        }
    }
}
