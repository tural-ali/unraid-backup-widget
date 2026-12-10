# Tower Backups, macOS desktop widget

A WidgetKit widget (medium and large) showing the same grid as the Unraid dashboard tile.
Large adds a Time Machine style line for each copy that is running or needs attention: provider, progress, time remaining, speed, space left.
A running copy is a grey dot inside a ring that fills with its progress, since widgets cannot animate.
Clicking the widget opens the Unraid dashboard.
The host app exists because macOS only offers widgets whose app is installed.

## Data

`copy-status.sh` on the Tower writes `/var/local/backup-status/widget.json` every minute.
It carries states, progress, free space and alerts, and no account emails.
That folder holds nothing else and is served tailnet-only by Tailscale:

```
tailscale serve --bg --https=7443 /var/local/backup-status
```

The setting lives in Tailscale's state on the flash drive, so it survives reboots.
The widget reads `https://<TOWER_HOST>:7443/widget.json` and keeps the last good copy.
Once the data is more than 10 minutes old, every dot turns orange, as on the dashboard tile.
macOS decides how often a widget refreshes; the widget asks for every 5 minutes.

## Build and install

The Tower's Tailscale name is set at build time and is never committed:

```
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then set TOWER_HOST
brew install xcodegen
./build.sh --install
```

`build.sh` generates the Xcode project, builds a Release, zips it to `dist/TowerBackups-<version>.zip`, and with `--install` copies it to `~/Applications` and launches it so macOS registers the widget.
It is signed ad hoc, so no Apple developer account is needed to run it on the Mac that built it.
Then right-click the desktop, choose Edit Widgets, and search for Backups.

The version follows the plugin's (`MARKETING_VERSION` in `project.yml`).
