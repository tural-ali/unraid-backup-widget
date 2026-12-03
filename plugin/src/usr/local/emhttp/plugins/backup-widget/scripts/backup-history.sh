#!/bin/bash
# Record one history sample per dataset, for the tile's sparkline.
#
# Runs just after the coverage collector so it samples fresh data. The work is in
# PHP because bo_record_history() reuses bo_state() - the same interpreter the
# renderers use - rather than reimplementing "is this dataset fully covered" in
# bash, where it would drift.
#
# Writes to /boot/config/plugins/backup-widget/history.tsv, on flash, because
# history that resets at every reboot is not history.
set -u
PLUGIN=/usr/local/emhttp/plugins/backup-widget/overview.php
[ -f "$PLUGIN" ] || exit 0
# Coverage starts at :05 and sometimes runs past :10; sampling while it still
# writes reads the previous pass (2026-12-03: a set added that day sampled as
# "none" and showed red). Wait for it, up to 30 minutes.
for _ in $(seq 180); do
  pgrep -f 'scripts/duplicacy-coverage[.]sh' > /dev/null 2>&1 || break
  sleep 10
done
# shellcheck disable=SC2016  # PHP code, expanded by PHP not the shell
php -r 'require $argv[1]; exit(bo_record_history() ? 0 : 1);' "$PLUGIN"
