import SwiftUI
import WidgetKit

struct BackupsEntry: TimelineEntry {
    let date: Date
    let status: BackupStatus?
}

struct BackupsProvider: TimelineProvider {
    func placeholder(in context: Context) -> BackupsEntry { BackupsEntry(date: .now, status: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (BackupsEntry) -> Void) {
        if context.isPreview { completion(BackupsEntry(date: .now, status: .sample)); return }
        Task { completion(BackupsEntry(date: .now, status: await StatusLoader.load())) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BackupsEntry>) -> Void) {
        Task {
            let status = await StatusLoader.load()
            let now = Date.now
            // Ask for a refresh every 5 minutes; macOS decides the real pace.
            // A second entry at the 10-minute mark turns the dots orange if no
            // fresh data arrived by then, even when the system skips a refresh.
            var entries = [BackupsEntry(date: now, status: status)]
            if let s = status {
                let staleAt = Date(timeIntervalSince1970: s.updated + 601)
                if staleAt > now { entries.append(BackupsEntry(date: staleAt, status: s)) }
            }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(300))))
        }
    }
}

struct BackupsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BackupsEntry

    var body: some View {
        Group {
            if let raw = entry.status {
                let s = raw.checkedForStaleness(now: entry.date)
                if family == .systemLarge { large(s) } else { medium(s) }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "externaldrive.badge.xmark").font(.system(size: 22)).foregroundStyle(Palette.attention)
                    Text("Tower unreachable").font(.system(size: 13, weight: .semibold))
                    Text(BackupStatus.host.isEmpty ? "No Tower host set at build time" : "Needs Tailscale to reach \(BackupStatus.host)").font(.system(size: 10)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .widgetURL(BackupStatus.dashboard)
        .containerBackground(.background, for: .widget)
    }

    private func medium(_ s: BackupStatus) -> some View { MediumLayout(status: s) }
    private func large(_ s: BackupStatus) -> some View { LargeLayout(status: s) }
}

struct BackupsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TowerBackups", provider: BackupsProvider()) { entry in
            BackupsWidgetView(entry: entry)
        }
        .configurationDisplayName("Backups")
        .description("Which Tower backups succeeded, which are running, which need attention.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

@main
struct BackupsWidgetBundle: WidgetBundle {
    var body: some Widget { BackupsWidget() }
}
