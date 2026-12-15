extension Eversense365 {
    class SetBleDisconnectResponse {}

    class SetBleDisconnectPacket: BasePacket {
        typealias T = SetBleDisconnectResponse

        var responseType: UInt8 {
            PacketIds.WriteResponseId.rawValue
        }

        var responseId: UInt8? {
            WriteIds.BleDisconnect.rawValue
        }

        let interval: TimeInterval
        init(interval: TimeInterval) {
            self.interval = interval
        }

        func getRequestData() -> Data {
            var data = Data([PacketIds.WriteCommandId.rawValue, WriteIds.BleDisconnect.rawValue])
            // UInt16(interval) traps on negative, NaN or out-of-range intervals;
            // clamp into the representable range instead.
            let seconds = interval.isFinite ? min(max(interval, 0), Double(UInt16.max)) : 0
            data.append(BinaryOperations.dataFrom16Bits(value: UInt16(seconds)))

            return data
        }

        func parseResponse(data _: Data) -> SetBleDisconnectResponse {
            SetBleDisconnectResponse()
        }
    }
}
