/// Lenient JSON decoding for server lists: one malformed record must not wipe
/// the whole list. Malformed records are skipped and counted; their contents
/// are never logged (records can carry follower emails/names).
enum LenientDecoding {
    private static let logger = EversenseLogger(category: "LenientDecoding")

    /// Decodes a bare JSON array element-by-element. Throws only when the top
    /// level is not a JSON array.
    static func decodeArray<T: Decodable>(_ type: T.Type, from data: Data) throws -> (items: [T], skipped: Int) {
        guard let objects = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "Expected a JSON array of \(T.self)")
            )
        }

        let (items, skipped) = decodeRecords(type, objects: objects)
        if skipped > 0 {
            logger.warning("Skipped \(skipped) malformed record(s) while decoding \(T.self)")
        }
        return (items, skipped)
    }

    /// Lenient counterpart of `ECMSResponse<[T]>`: validates the envelope
    /// (success flag and error summaries) then decodes the `data` array
    /// element-by-element. Throws when the envelope reports failure or the
    /// payload is not an array.
    static func decodeECMSArray<T: Decodable>(_ type: T.Type, from data: Data) throws -> (items: [T], skipped: Int) {
        let envelope = try JSONDecoder().decode(ECMSEnvelopeStatus.self, from: data)
        guard envelope.success != false else {
            let reasons = (envelope.errors ?? []).map(\.summary).filter { !$0.isEmpty }
            throw NSError(
                domain: "ECMS rejected request",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: reasons.isEmpty ? "ECMS success=false" : reasons.joined(separator: "; ")]
            )
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "Expected a JSON object envelope")
            )
        }

        guard let payload = json["data"] ?? json["Data"] else {
            return ([], 0)
        }

        guard let objects = payload as? [Any] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "Expected `data` to be a JSON array")
            )
        }

        let (items, skipped) = decodeRecords(type, objects: objects)
        if skipped > 0 {
            logger.warning("Skipped \(skipped) malformed record(s) while decoding \(T.self)")
        }
        return (items, skipped)
    }

    private static func decodeRecords<T: Decodable>(_ type: T.Type, objects: [Any]) -> (items: [T], skipped: Int) {
        let decoder = JSONDecoder()
        var items: [T] = []
        var skipped = 0

        for object in objects {
            guard let record = try? JSONSerialization.data(withJSONObject: object),
                  let item = try? decoder.decode(T.self, from: record)
            else {
                skipped += 1
                continue
            }
            items.append(item)
        }

        return (items, skipped)
    }
}