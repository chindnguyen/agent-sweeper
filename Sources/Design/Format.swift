import Foundation

// MARK: - Number & date formatting (SPEC §12)
//
// Sizes use decimal units (like Finder) and the decimal separator of the UI language:
// VI `30,2 GB`, EN `30.2 GB`. Under 1 GB sizes are whole MB; 1–100 GB get one decimal.

enum Fmt {
    static func bytes(_ value: Int64?, vietnamese: Bool = L10n.isVietnamese()) -> String {
        guard let value else { return "—" }
        let v = Double(max(0, value))
        let sep = vietnamese ? "," : "."
        func dec1(_ x: Double) -> String {
            let r = (x * 10).rounded() / 10
            if r == r.rounded() { return String(Int(r)) + sep + "0" }
            return String(format: "%.1f", r).replacingOccurrences(of: ".", with: sep)
        }
        let kb = 1_000.0, mb = 1_000_000.0, gb = 1_000_000_000.0, tb = 1_000_000_000_000.0
        if v >= tb { return dec1(v / tb) + " TB" }
        if v >= 100 * gb { return String(Int((v / gb).rounded())) + " GB" }
        if v >= gb { return dec1(v / gb) + " GB" }
        if v >= mb { return String(Int((v / mb).rounded())) + " MB" }
        if v >= kb { return String(Int((v / kb).rounded())) + " KB" }
        return v == 0 ? "0 MB" : "\(Int(v)) B"
    }

    /// Group totals in the design read in GB once they pass ~0.5 GB ("0,6 GB", "0,8 GB").
    static func groupBytes(_ value: Int64, vietnamese: Bool = L10n.isVietnamese()) -> String {
        if value >= 500_000_000 && value < 1_000_000_000 {
            let sep = vietnamese ? "," : "."
            let r = (Double(value) / 1_000_000_000 * 10).rounded() / 10
            return r >= 1 ? "1\(sep)0 GB" : "0\(sep)\(Int((r * 10).rounded())) GB"
        }
        return bytes(value, vietnamese: vietnamese)
    }

    /// Free/used disk space in whole GB, as the design writes it ("20 GB free", "External 51 GB free").
    static func diskBytes(_ value: Int64) -> String {
        let gb = Double(max(0, value)) / 1_000_000_000
        if gb >= 1000 { return bytes(value) }
        return "\(Int(gb.rounded())) GB"
    }

    /// "Today" / "Yesterday" / "2 days ago" / "3 months ago" / "2 years ago"; "—" when unknown.
    static func relative(_ date: Date?, now: Date = Date(), vietnamese: Bool = L10n.isVietnamese()) -> String {
        guard let date else { return "—" }
        let cal = Calendar(identifier: .gregorian)
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
        if days <= 0 { return vietnamese ? "Hôm nay" : "Today" }
        if days == 1 { return vietnamese ? "Hôm qua" : "Yesterday" }
        if days < 31 { return vietnamese ? "\(days) ngày trước" : "\(days) days ago" }
        if days < 365 {
            let m = max(1, days / 30)
            return vietnamese ? "\(m) tháng trước" : (m == 1 ? "1 month ago" : "\(m) months ago")
        }
        let y = max(1, days / 365)
        return vietnamese ? "\(y) năm trước" : (y == 1 ? "1 year ago" : "\(y) years ago")
    }

    /// Idle duration for worktrees: "17 days" / "17 ngày".
    static func idle(_ date: Date?, now: Date = Date(), vietnamese: Bool = L10n.isVietnamese()) -> String {
        guard let date else { return "—" }
        let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
        if vietnamese { return "\(days) ngày" }
        return days == 1 ? "1 day" : "\(days) days"
    }

    /// "09:48"
    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// "Today, 08:20" / "Hôm nay, 08:20" / "12/12, 08:20"
    static func dayTime(_ date: Date, now: Date = Date(), vietnamese: Bool = L10n.isVietnamese()) -> String {
        let cal = Calendar(identifier: .gregorian)
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
        let t = time(date)
        if days == 0 { return (vietnamese ? "Hôm nay, " : "Today, ") + t }
        if days == 1 { return (vietnamese ? "Hôm qua, " : "Yesterday, ") + t }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = vietnamese ? "dd/MM" : "MMM d"
        return f.string(from: date) + ", " + t
    }

    /// A path cut down to start at its project folder: `/Volumes/External/code/pixel-lab/.claude/worktrees/x`
    /// with project `/Volumes/External/code/pixel-lab` → `…/pixel-lab/.claude/worktrees/x`. Paths outside the
    /// project, and projects right in home (`~/pixel-lab/…` is already short), fall back to `abbreviate`.
    /// The full path stays in the detail panel.
    static func shortPath(_ path: String, project: String?, home: String) -> String {
        if let project, !project.isEmpty, project != "/", path == project || path.hasPrefix(project + "/") {
            let parent = (project as NSString).deletingLastPathComponent
            if parent == home { return abbreviate(path, home: home) }
            return "…/" + path.dropFirst(parent.count + 1)
        }
        return abbreviate(path, home: home)
    }

    /// `/Users/me/.npm/_cacache` → `~/.npm/_cacache`.
    static func abbreviate(_ path: String, home: String) -> String {
        guard !home.isEmpty else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
