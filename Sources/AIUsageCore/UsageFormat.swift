import Foundation

public enum UsageFormat {
    /// 1234 → "1.2K", 1_234_567 → "1.2M", 2_500_000_000 → "2.5B"
    public static func tokens(_ value: Int) -> String {
        let v = Double(value)
        switch v {
        case 1_000_000_000...: return String(format: "%.1fB", v / 1_000_000_000)
        case 1_000_000...: return String(format: "%.1fM", v / 1_000_000)
        case 1_000...: return String(format: "%.1fK", v / 1_000)
        default: return "\(value)"
        }
    }

    public static func cost(_ value: Double) -> String {
        String(format: "$%.2f", value)
    }
}
