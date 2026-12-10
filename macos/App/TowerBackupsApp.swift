import SwiftUI
import WidgetKit

/// Host app for the Backups desktop widget. macOS only offers a widget whose
/// app is installed; the window shows the live status and how to add it.
@main
struct TowerBackupsApp: App {
    var body: some Scene {
        WindowGroup("Tower Backups") {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}

struct ContentView: View {
    @State private var status: BackupStatus?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Group {
                if let s = status?.checkedForStaleness() {
                    VStack(alignment: .leading, spacing: 10) {
                        BackupGrid(status: s, rowHeight: 26)
                        let details = detailCells(s)
                        if !details.isEmpty {
                            Divider()
                            ForEach(Array(details.enumerated()), id: \.offset) { _, d in
                                DetailRow(status: s, rowName: d.0, cell: d.1)
                            }
                        }
                        HStack { Spacer(); UpdatedFooter(status: s) }
                    }
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Text("The Tower is unreachable. Tailscale must be connected.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))

            Text("To add the widget, right-click the desktop, choose Edit Widgets, and search for Backups.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Unraid Dashboard") { if let u = BackupStatus.dashboard { NSWorkspace.shared.open(u) } }
                    .disabled(BackupStatus.dashboard == nil)
                Spacer()
                Button("Refresh") { Task { await refresh() } }.keyboardShortcut("r")
            }
        }
        .padding(20)
        .frame(width: 420)
        .task { await refresh() }
    }

    private func refresh() async {
        loading = true
        status = await StatusLoader.load()
        loading = false
        WidgetCenter.shared.reloadAllTimelines()
    }
}
