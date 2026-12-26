import Foundation

enum Decode {
    private static let stops: [Double] = [
        1, 1.1, 1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5, 4, 4.5, 5, 5.6, 6.3, 7.1, 8, 9, 10,
        11, 13, 14, 16, 18, 20, 22, 25, 29, 32, 36, 40, 45, 51, 57, 64, 72, 81, 91,
    ]
    private static let speeds: [Double] = [
        1, 1.3, 1.6, 2, 2.5, 3.2, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160,
        200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000,
        10000, 12800, 16000, 20000, 25600, 32000,
    ]
    private static let isos: [Double] = [
        50, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000,
        5000, 6400, 8000, 10000, 12800, 16000, 20000, 25600, 32000, 40000, 51200, 102400, 204800,
    ]

    /// Nearest marked value, or nil when the code isn't close to any of them.
    private static func snap(_ x: Double, _ list: [Double]) -> Double? {
        guard let best = list.min(by: { abs(log2($0 / x)) < abs(log2($1 / x)) }),
              abs(log2(best / x)) < 0.17 else { return nil }
        return best
    }

    private static func trim(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(x) }

    // Canon codes count in eighths of a stop.
    static func canonAperture(_ c: Int) -> String? {
        guard c >= 8, c < 0x78 else { return nil }
        return snap(pow(2, Double(c - 8) / 16), stops).map { "f/" + trim($0) }
    }

    static func canonShutter(_ c: Int) -> String? {
        if c == 0x0C { return "Bulb" }
        guard c >= 0x10, c < 0xB0 else { return nil }
        let seconds = pow(2, Double(0x38 - c) / 8)
        if seconds >= 0.99 { return snap(seconds, speeds).map { trim($0) + " s" } }
        return snap(1 / seconds, speeds).map { "1/" + trim($0) + " s" }
    }

    static func canonISO(_ c: Int) -> String? {
        if c == 0 { return "Auto" }
        guard c >= 0x40, c < 0xA8 else { return nil }
        return snap(100 * pow(2, Double(c - 0x48) / 8), isos).map { trim($0) }
    }

    static func canonBattery(_ c: Int) -> String {
        [0: "Low", 1: "50%", 2: "100%", 4: "75%", 5: "25%"][c] ?? "Unknown (code \(c))"
    }

    /// Canon sends its counters as [size, 1, A, B]. Total releases can never be below mechanical ones.
    static func canonReleaseCounter(_ raw: [UInt8]) -> (low: Int, high: Int)? {
        var r = ByteReader(Data(raw))
        guard raw.count >= 16, let size = try? r.integer(UInt32.self), size == 16,
              (try? r.integer(UInt32.self)) != nil,
              let a = try? r.integer(UInt32.self), let b = try? r.integer(UInt32.self),
              a < 100_000_000, b < 100_000_000 else { return nil }
        return (Int(min(a, b)), Int(max(a, b)))
    }

    static func canonString(_ raw: [UInt8]) -> String {
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Most Fujis keep the count in the top 16 bits; the X-M5 reports it plainly.
    static func fujiShots(_ raw: Int64, model: String) -> Int {
        model == "X-M5" ? Int(raw) : Int((raw & 0xFFFF_FFFF) >> 16)
    }

    static func standard(_ code: UInt16, _ v: PTPValue) -> String {
        guard let n = v.number else { return v.text }
        switch code {
        case 0x5001: return "\(n)%"
        case 0x5007 where n > 0 && n < 0xFFFF: return "f/" + trim(Double(n) / 100)
        case 0x5008: return trim(Double(n) / 100) + " mm"
        case 0x500D where n > 0 && n < 0xFFFF_FFFD:
            let s = Double(n) / 10_000
            return s >= 0.3 ? trim(s) + " s" : "1/\(Int((1 / s).rounded())) s"
        case 0x5010: return String(format: "%+.1f EV", Double(n) / 1000)
        default: return v.text
        }
    }

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        return f
    }

    /// Canon stores its wall clock as if it were UTC, so compare wall clock with wall clock.
    static func canonClock(_ seconds: UInt32, now: Date, zone: TimeZone = .current) -> ClockReading {
        let wall = Date(timeIntervalSince1970: Double(seconds))
        let macWall = now.addingTimeInterval(Double(zone.secondsFromGMT(for: now)))
        return ClockReading(
            cameraTime: formatter("yyyy-MM-dd HH:mm:ss", .gmt).string(from: wall),
            offsetSeconds: Int(wall.timeIntervalSince(macWall).rounded()))
    }

    /// Standard form: 20261225T143005, sometimes followed by tenths or a zone.
    static func ptpClock(_ text: String, now: Date, zone: TimeZone = .current) -> ClockReading? {
        guard let date = formatter("yyyyMMdd'T'HHmmss", zone).date(from: String(text.prefix(15))) else { return nil }
        return ClockReading(cameraTime: formatter("yyyy-MM-dd HH:mm:ss", zone).string(from: date),
                            offsetSeconds: Int(date.timeIntervalSince(now).rounded()))
    }
}
