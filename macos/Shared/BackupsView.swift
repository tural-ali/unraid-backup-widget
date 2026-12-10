import SwiftUI

/// Colours shared with the dashboard tile (tile.css).
enum Palette {
    static let ok = Color(red: 0x1F / 255, green: 0x9D / 255, blue: 0x55 / 255)
    static let attention = Color(red: 0xE2 / 255, green: 0x7B / 255, blue: 0x0C / 255)
    static let running = Color(red: 0x7B / 255, green: 0x84 / 255, blue: 0x94 / 255)
    static let bar = Color(red: 0x2F / 255, green: 0x7C / 255, blue: 0xF6 / 255)
}

/// One copy's dot. A widget cannot blink, so a running copy is a grey dot
/// inside a ring that fills with its progress.
struct StatusDot: View {
    let cell: BackupStatus.Cell
    var size: CGFloat = 11

    var body: some View {
        switch cell.state {
        case "ok":
            Circle().fill(Palette.ok).frame(width: size, height: size)
        case "running":
            ZStack {
                Circle().stroke(Palette.running.opacity(0.25), lineWidth: 2)
                Circle().trim(from: 0, to: CGFloat((cell.run?.pct ?? 0) / 100))
                    .stroke(Palette.running, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Circle().fill(Palette.running).frame(width: size - 6, height: size - 6)
            }
            .frame(width: size + 4, height: size + 4)
        default:
            Circle().fill(Palette.attention).frame(width: size, height: size)
        }
    }
}

/// The column icons, drawn with SF Symbols at one weight and height.
struct ColumnIcon: View {
    let column: String
    var body: some View {
        Group {
            switch column {
            case "versioned": Image(systemName: "clock.arrow.circlepath")
            case "mirror":
                HStack(spacing: 1) {
                    Image(systemName: "folder")
                    Image(systemName: "arrow.right").font(.system(size: 7, weight: .semibold))
                    Image(systemName: "folder")
                }
            default: Image(systemName: "icloud.and.arrow.up")
            }
        }
        .font(.system(size: 12, weight: .regular))
        .foregroundStyle(.secondary)
        .frame(height: 14)
    }

    static func label(_ column: String) -> String {
        ["versioned": "Versioned", "mirror": "1-way mirror", "upload": "1-way upload"][column] ?? column
    }
}

/// The 4 x 3 grid: datasets by backup type, one dot per configured copy.
struct BackupGrid: View {
    let status: BackupStatus
    var rowHeight: CGFloat = 21
    var showsTitle = true

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow(alignment: .bottom) {
                Group {
                    if showsTitle {
                        Text("Backups").font(.system(size: 13, weight: .semibold))
                    } else {
                        Color.clear.frame(height: 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(BackupStatus.columns, id: \.self) { col in
                    VStack(spacing: 2) {
                        ColumnIcon(column: col)
                        Text(ColumnIcon.label(col)).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(width: 68)
                }
            }
            .padding(.bottom, 4)
            ForEach(status.rows) { row in
                Divider().gridCellUnsizedAxes(.horizontal).opacity(0.6)
                GridRow {
                    Text(row.name).font(.system(size: 12)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(BackupStatus.columns, id: \.self) { col in
                        Group {
                            if let c = status.cell(row.id, col) { StatusDot(cell: c) } else { Color.clear }
                        }
                        .frame(width: 68, height: rowHeight)
                    }
                }
            }
        }
    }
}

/// A Time Machine style line for a copy that is running or needs attention:
/// provider logo, "Dataset → Destination", progress or the alert.
struct DetailRow: View {
    let status: BackupStatus
    let rowName: String
    let cell: BackupStatus.Cell

    var body: some View {
        let dest = status.dests[cell.dest]
        HStack(alignment: .top, spacing: 9) {
            ProviderLogo(key: cell.dest).frame(width: 20, height: 20).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("\(rowName) to \(dest?.name ?? "Unavailable")").font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 4)
                    if let free = Fmt.bytes(dest?.free) {
                        Text("\(free) available").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                if cell.state == "running", let run = cell.run {
                    if let p = run.pct {
                        ProgressBar(fraction: min(max(p, 0), 100) / 100).padding(.vertical, 2)
                        Text([Fmt.pct(p) + " done", Fmt.remaining(run.eta), Fmt.rate(run.speed)]
                            .compactMap { $0 }.joined(separator: " – "))
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("Backing up").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                } else {
                    Text(cell.alerts.first ?? "Needs attention").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.attention).lineLimit(2)
                }
            }
        }
    }
}

/// A thin Time Machine style bar, drawn by hand: ProgressView does not
/// always render inside widgets.
struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule().fill(Palette.bar).frame(width: max(5, g.size.width * fraction))
            }
        }
        .frame(height: 5)
    }
}

struct ProviderLogo: View {
    let key: String
    var body: some View {
        switch key {
        case "g": Image("GoogleDrive").resizable().scaledToFit()
        case "d", "d2": Image("Dropbox").resizable().scaledToFit()
        case "a": Image("AmazonPhotos").resizable().scaledToFit()
        default: Image(systemName: "externaldrive").resizable().scaledToFit().foregroundStyle(.secondary)
        }
    }
}

/// Copies worth a line in the large widget: running first, then attention.
func detailCells(_ s: BackupStatus) -> [(String, BackupStatus.Cell)] {
    var out: [(String, BackupStatus.Cell, Int)] = []
    for row in s.rows {
        for col in BackupStatus.columns {
            guard let c = s.cell(row.id, col) else { continue }
            if c.state == "running" { out.append((row.name, c, 0)) }
            else if c.state != "ok" { out.append((row.name, c, 1)) }
        }
    }
    return out.sorted { $0.2 < $1.2 }.map { ($0.0, $0.1) }
}

struct UpdatedFooter: View {
    let status: BackupStatus
    var body: some View {
        Text("Updated \(Fmt.when(status.updated))")
            .font(.system(size: 9)).foregroundStyle(.tertiary)
    }
}

/// The widget's two sizes, shared with the app window.
struct MediumLayout: View {
    let status: BackupStatus
    var body: some View { BackupGrid(status: status, rowHeight: 21) }
}

struct LargeLayout: View {
    let status: BackupStatus
    var body: some View {
        let details = detailCells(status)
        VStack(alignment: .leading, spacing: 10) {
            BackupGrid(status: status, rowHeight: 24)
            Divider()
            if details.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.ok)
                    Text("All backups are up to date").font(.system(size: 12, weight: .medium))
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(details.prefix(3).enumerated()), id: \.offset) { _, d in
                        DetailRow(status: status, rowName: d.0, cell: d.1)
                    }
                    if details.count > 3 {
                        Text("and \(details.count - 3) more").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack { Spacer(); UpdatedFooter(status: status) }
        }
    }
}
