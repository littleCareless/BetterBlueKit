import Foundation

/// Presentation only. Never use these strings as API parameters or cache keys.
public enum ChinaDisplayTime {
    public static let zone = TimeZone(identifier: "Asia/Shanghai")!
    public static let locale = Locale(identifier: "zh_CN@hours=h23")
    public static let calendar: Calendar = {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = zone
        result.locale = locale
        return result
    }()

    public static func day(_ date: Date, year: Bool = true) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return (year ? "\(c.year!)年" : "") + "\(c.month!)月\(c.day!)日"
    }

    public static func clock(_ date: Date, seconds: Bool = false) -> String {
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d", c.hour!, c.minute!) + (seconds ? String(format: ":%02d", c.second!) : "")
    }

    public static func record(_ date: Date, seconds: Bool = false) -> String {
        day(date) + " " + clock(date, seconds: seconds)
    }

    public static func compact(_ date: Date, seconds: Bool = false, now: Date = .now) -> String {
        let label: String
        if calendar.isDate(date, inSameDayAs: now) {
            label = "今天"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            label = "昨天"
        } else {
            label = day(date, year: !calendar.isDate(date, equalTo: now, toGranularity: .year))
        }
        return label + " " + clock(date, seconds: seconds)
    }

    public static func month(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        guard digits.count == 6, let year = Int(digits.prefix(4)), (1900...2199).contains(year),
              let month = Int(digits.suffix(2)), (1...12).contains(month) else { return raw }
        return "\(year)年\(month)月"
    }
}
