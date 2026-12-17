import Foundation

/// ISO-8601 handling for the backend's UTC timestamps.
///
/// The server returns timestamps with fractional seconds
/// (`2026-12-10T12:13:03.346887Z`) and accepts any timezone-aware
/// ISO-8601 value. `JSONDecoder`'s built-in `.iso8601` strategy does not
/// reliably parse fractional seconds on every platform, so decoding
/// tries an ISO-8601 formatter with fractional seconds first, then
/// without, then a set of explicit patterns as a fallback.
///
/// Encoding always emits whole seconds with `Z` (`...T12:13:03Z`).
/// That keeps a retry byte-identical to the original upload, which is
/// what the backend's idempotency comparison relies on.
public enum FlexibleISO8601 {
    // Formatters are created fresh on every call: Foundation formatters
    // are not Sendable (and not thread-safe to share), and Swift 6
    // forbids shared static instances. Date parsing happens once per
    // API object, so the cost is negligible.

    private static func isoFormatter(fractional: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractional
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter
    }

    private static let fallbackPatterns = [
        "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX",
        "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
        "yyyy-MM-dd'T'HH:mm:ssXXXXX",
    ]

    public static func decode(_ string: String) -> Date? {
        if let date = isoFormatter(fractional: true).date(from: string) { return date }
        if let date = isoFormatter(fractional: false).date(from: string) { return date }
        for pattern in fallbackPatterns {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = pattern
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }

    public static func encode(_ date: Date) -> String {
        isoFormatter(fractional: false).string(from: date)
    }
}

/// A `JSONDecoder` that understands the backend's timestamps.
public func makeJSONDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let date = FlexibleISO8601.decode(string) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "not an ISO-8601 date: \(string)"
            )
        }
        return date
    }
    return decoder
}

/// A `JSONEncoder` that writes timestamps the backend accepts
/// (timezone-aware, `Z`).
public func makeJSONEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, encoder in
        var container = encoder.singleValueContainer()
        try container.encode(FlexibleISO8601.encode(date))
    }
    return encoder
}

/// The server's error body shape: `{"detail": "..."}`. The detail
/// strings never contain clipboard content, so surfacing them is safe.
struct ErrorDetail: Decodable {
    var detail: String?
}
