import Foundation

/// The Tower's backup status, as copy-status.sh writes it to
/// /var/local/backup-status/widget.json (served tailnet-only on :7443).
struct BackupStatus: Codable {
    struct Row: Codable, Identifiable { let id: String; let name: String }
    struct Dest: Codable { let name: String; let free: Double? }
    struct Run: Codable { let pct: Double?; let done: Double?; let total: Double?; let eta: Double?; let speed: Double? }
    struct Cell: Codable {
        var state: String
        let dest: String
        let last_ok: Double
        var run: Run?
        var alerts: [String]
        let tool: String?
    }

    let updated: Double
    let rows: [Row]
    let dests: [String: Dest]
    var cells: [String: Cell]

    static let columns = ["versioned", "mirror", "upload"]
    /// The Tower's Tailscale name, set at build time from Config/Local.xcconfig
    /// (TOWER_HOST) so the public repository carries no tailnet name.
    static let host: String = {
        let h = (Bundle.main.object(forInfoDictionaryKey: "TowerHost") as? String) ?? ""
        return h.contains("$(") ? "" : h
    }()
    static let url: URL? = host.isEmpty ? nil : URL(string: "https://\(host):7443/widget.json")
    static let dashboard: URL? = host.isEmpty ? nil : URL(string: "https://\(host)/Dashboard")

    /// Same rule as the dashboard tile: data older than 10 minutes proves
    /// nothing, so no copy may show as successful or running.
    func checkedForStaleness(now: Date = .now) -> BackupStatus {
        guard now.timeIntervalSince1970 - updated > 600 else { return self }
        var s = self
        let note = "Status not updated since \(Fmt.when(updated)); the monitor may have stopped."
        for key in s.cells.keys {
            s.cells[key]!.state = "attention"
            s.cells[key]!.run = nil
            s.cells[key]!.alerts.insert(note, at: 0)
        }
        return s
    }

    func cell(_ row: String, _ col: String) -> Cell? { cells["\(row).\(col)"] }
}

enum StatusLoader {
    private static let cacheKey = "lastWidgetJSON"

    /// Fetches fresh status; falls back to the last good copy if the Tower is
    /// unreachable (the staleness check then turns it orange once it ages).
    static func load() async -> BackupStatus? {
        guard let url = BackupStatus.url else { return cached() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let s = try? JSONDecoder().decode(BackupStatus.self, from: data) {
            UserDefaults.standard.set(data, forKey: cacheKey)
            return s
        }
        return cached()
    }

    static func cached() -> BackupStatus? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(BackupStatus.self, from: data)
    }
}

enum Fmt {
    static func bytes(_ b: Double?) -> String? {
        guard let b else { return nil }
        if b >= 1e12 { return String(format: "%.2f TB", b / 1e12) }
        if b >= 1e9 { return String(format: "%.2f GB", b / 1e9) }
        if b >= 1e6 { return String(format: "%.0f MB", b / 1e6) }
        return String(format: "%.0f KB", b / 1e3)
    }

    static func rate(_ b: Double?) -> String? {
        guard let b, b > 0 else { return nil }
        if b >= 1e9 { return String(format: "%.2f GB/s", b / 1e9) }
        if b >= 1e6 { return String(format: "%.1f MB/s", b / 1e6) }
        return String(format: "%.0f KB/s", b / 1e3)
    }

    /// Time Machine's wording: "About 6 hours remaining".
    static func remaining(_ s: Double?) -> String? {
        guard let s else { return nil }
        if s < 60 { return "Less than a minute remaining" }
        if s < 5400 { let m = Int((s / 60).rounded()); return "About \(m) minute\(m == 1 ? "" : "s") remaining" }
        if s < 129_600 { return "About \(Int((s / 3600).rounded())) hours remaining" }
        return "About \(Int((s / 86400).rounded())) days remaining"
    }

    static func when(_ t: Double) -> String {
        guard t > 0 else { return "never" }
        let d = Date(timeIntervalSince1970: t)
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return "Today, \(time)" }
        if cal.isDateInYesterday(d) { return "Yesterday, \(time)" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    static func pct(_ p: Double) -> String {
        p.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(p))%" : String(format: "%.1f%%", p)
    }
}

extension BackupStatus {
    /// A plausible sample for the widget gallery and placeholders.
    static let sample: BackupStatus = {
        let now = Date.now.timeIntervalSince1970
        func ok(_ dest: String) -> Cell { Cell(state: "ok", dest: dest, last_ok: now - 3600, run: nil, alerts: [], tool: nil) }
        return BackupStatus(
            updated: now,
            rows: [.init(id: "archive", name: "Camera archive"), .init(id: "immich", name: "Immich"),
                   .init(id: "paperless", name: "Paperless"), .init(id: "appdata", name: "Appdata")],
            dests: ["g": .init(name: "Google Drive", free: 2.09e12), "d": .init(name: "Dropbox 1", free: 2.77e11),
                    "d2": .init(name: "Dropbox 2", free: 3.1e12), "a": .init(name: "Amazon Photos", free: nil)],
            cells: [
                "archive.versioned": ok("g"),
                "archive.mirror": Cell(state: "running", dest: "d2", last_ok: 0,
                                       run: Run(pct: 30, done: 2.35e11, total: 7.9e11, eta: 28_000, speed: 1.9e7),
                                       alerts: [], tool: nil),
                "archive.upload": ok("a"), "immich.versioned": ok("g"),
                "immich.mirror": Cell(state: "attention", dest: "d", last_ok: 0, run: nil,
                                      alerts: ["No copy has been made yet."], tool: nil),
                "immich.upload": ok("a"), "paperless.versioned": ok("g"), "paperless.mirror": ok("d"),
                "appdata.versioned": ok("g"), "appdata.mirror": ok("d"),
            ])
    }()
}
