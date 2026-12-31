extension EversenseE3 {
    class PingResponse {
        let transmitterId: String

        init(transmitterId: String) {
            self.transmitterId = transmitterId
        }
    }

    class PingPacket: BasePacket {
        typealias T = PingResponse

        var responseType: UInt8 {
            PacketIds.pingResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        func getRequestData() -> Data {
            var data = Data([0x01])

            let checksum = BinaryOperations.generateChecksumCRC16(data: data)
            data.append(BinaryOperations.dataFrom16Bits(value: checksum))

            return data
        }

        func parseResponse(data: Data) throws -> PingResponse {
            guard data.count >= 4 else {
                logger.error("Ping response too short - count: \(data.count)")
                throw PacketError.responseTooShort(count: data.count)
            }

            return PingResponse(
                transmitterId: "\(data.subdata(in: 0 ..< 4).toUInt64() ?? 0)"
            )
        }
    }
}
