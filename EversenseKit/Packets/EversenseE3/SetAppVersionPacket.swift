extension EversenseE3 {
    class SetAppVersionResponse {}

    class SetAppVersionPacket: BasePacket {
        typealias T = SetAppVersionResponse

        private let appVersion: Data
        var responseType: UInt8 {
            PacketIds.writeFourByteSerialFlashRegisterResponseId.rawValue
        }

        var responseId: UInt8? {
            nil
        }

        init(appVersion: Data) {
            self.appVersion = appVersion
        }

        func getRequestData() -> Data {
            CommandOperations.writeFourByteSerialFlashRegister(memoryAddress: FlashMemory.appVersion, data: appVersion)
        }

        func parseResponse(data _: Data) -> SetAppVersionResponse {
            SetAppVersionResponse()
        }

        public static func parseAppVersion(version: String) -> Data? {
            let splitted = version.split(separator: ".")
            guard splitted.count >= 3,
                let i0 = Int(splitted[0]), let i1 = Int(splitted[1]), let i2 = Int(splitted[2])
            else {
                return nil
            }

            // The wire bytes below narrow each component to UInt8; reject
            // out-of-range components instead of trapping. The asymmetric
            // (i2 low, i2 high, i1, i0) layout is intentional (#88).
            guard (0 ... 255).contains(i0), (0 ... 255).contains(i1), (0 ... 255).contains(i2) else {
                return nil
            }

            return Data([
                UInt8(i2),
                UInt8((i2 & 0xFF00) >> 8),
                UInt8(i1),
                UInt8(i0)
            ])
        }
    }
}
