import CryptoKit
import Foundation

// Canonical JSON serialization matching the Eversense 365 app's convertJsonToMd5
// (Gson serializeNulls + disableHtmlEscaping, Formatting.None) plus MD5 lowercase hex.
// Self-contained on purpose: swap these internals to adopt a maintainer-supplied recipe.
enum ECMSCanonicalJSON {
    typealias Field = (String, Value)

    enum Value {
        case string(String)
        case int(Int)
        case null
    }

    static func arrayString(_ items: [[Field]]) -> String {
        var json = "["
        for (index, item) in items.enumerated() {
            if index > 0 {
                json += ","
            }
            json += objectString(item)
        }
        return json + "]"
    }

    static func objectString(_ fields: [Field]) -> String {
        var json = "{"
        for (index, field) in fields.enumerated() {
            if index > 0 {
                json += ","
            }
            json += quotedString(field.0)
            json += ":"
            json += valueString(field.1)
        }
        return json + "}"
    }

    static func quotedString(_ value: String) -> String {
        var quoted = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"":
                quoted += "\\\""
            case "\\":
                quoted += "\\\\"
            case "\u{08}":
                quoted += "\\b"
            case "\u{09}":
                quoted += "\\t"
            case "\u{0A}":
                quoted += "\\n"
            case "\u{0C}":
                quoted += "\\f"
            case "\u{0D}":
                quoted += "\\r"
            default:
                if scalar.value < 0x20 {
                    quoted += String(format: "\\u%04x", scalar.value)
                } else {
                    quoted.unicodeScalars.append(scalar)
                }
            }
        }
        return quoted + "\""
    }

    static func md5Hex(_ canonicalJSON: String) -> String {
        Insecure.MD5.hash(data: Data(canonicalJSON.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func valueString(_ value: Value) -> String {
        switch value {
        case .string(let value):
            return quotedString(value)
        case .int(let value):
            return String(value)
        case .null:
            return "null"
        }
    }
}

typealias ECMSCanonicalField = ECMSCanonicalJSON.Field
