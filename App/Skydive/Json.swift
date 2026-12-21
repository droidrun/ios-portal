import Foundation

typealias JSON = [String: Any]

enum Json {
    static func parse(_ text: String) -> JSON? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSON
    }

    static func string(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

    /// A number that is not a JSON boolean.
    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, !isBool(n) else { return nil }
        return n.doubleValue
    }

    /// A number cut to a whole one, or nil where it has no place in an Int64, which `Int64(_:)` would trap on.
    static func whole(_ value: Double) -> Int64? { Int64(exactly: value.rounded(.towardZero)) }

    /// How a value reads in a log line.
    static func describe(_ value: Any?) -> String {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return isBool(n) ? (n.boolValue ? "true" : "false") : n.stringValue
        case nil, is NSNull: return "null"
        case let other?: return string(other)
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    /// The string at `key`; numbers and booleans read as text, missing or null as `fallback`.
    func str(_ key: String, _ fallback: String = "") -> String {
        switch self[key] {
        case nil, is NSNull: return fallback
        case let other?: return Json.describe(other)
        }
    }

    func num(_ key: String) -> Double? { Json.number(self[key]) }

    func int64(_ key: String, _ fallback: Int64) -> Int64 {
        if let n = num(key) { return Json.whole(n) ?? fallback }
        if let s = self[key] as? String, let v = Int64(s) { return v }
        return fallback
    }

    func obj(_ key: String) -> JSON? { self[key] as? JSON }

    func arr(_ key: String) -> [Any]? { self[key] as? [Any] }

    func has(_ key: String) -> Bool { self[key] != nil }
}
