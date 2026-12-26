import Foundation

enum QuotaResetFormatter {
    private static func components(_ reset: Date, now: Date) -> (days: Int, hours: Int, minutes: Int)? {
        guard let minutes = Int(exactly: (reset.timeIntervalSince(now) / 60).rounded(.down)), minutes > 0 else { return nil }
        return (minutes / 1440, (minutes % 1440) / 60, minutes % 60)
    }
    static func duration(_ reset: Date, now: Date) -> String? {
        guard let t = components(reset, now: now) else { return nil }
        return "\(t.days)d \(t.hours)h \(t.minutes)m"
    }
    static func compact(_ reset: Date?, now: Date) -> String {
        guard let reset else { return "—" }
        guard let t = components(reset, now: now) else { return reset > now ? "1분 미만" : "갱신 필요" }
        if t.days > 0 { return "\(t.days)일 \(t.hours)시간" }
        if t.hours > 0 { return "\(t.hours)시간 \(t.minutes)분" }
        return "\(t.minutes)분"
    }
    static func text(_ reset: Date, now: Date) -> String {
        guard let duration = duration(reset, now: now) else { return "Reset due · refresh for the latest quota" }
        return "Resets in \(duration) · " + reset.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
