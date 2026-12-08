#!/bin/bash
# Writes a compact status file for the Duplicacy dashboard tile.
# Runs every minute from cron. Cheap: tail + regex on the current log.
# Output is an ini file so the .page can parse_ini_file() it defensively.
set -u
# Configuration, shared with the settings page and the renderers. KEY="value" so
# this file is both parse_ini_file-able and source-able - one file, no second
# parser to drift. Absent config falls back to the defaults below.
CONF=/boot/config/plugins/backup-widget/config
# shellcheck source=/dev/null
[ -f "$CONF" ] && . "$CONF"
: "${DUP_DIR:=/mnt/user/appdata/duplicacy}"
: "${RCLONE_DIR:=/mnt/user/appdata/rclone}"

D=$DUP_DIR
OUT=/var/local/emhttp/duplicacy.ini
TMP="$OUT.tmp"
LOG="$D/logs/backup-$(date +%F).log"
PLOG="$D/logs/paperless-$(date +%F).log"

status="idle"; repo=""; storage=""; pct=""; speed=""; eta=""; own=""

# The repo a backup process belongs to, from its working directory; fails for a
# directory that is no known repo. Real paths count too: appdata is a symlink
# into the cache pool, so the Immich media backup runs under /mnt/cache.
repo_for_cwd() {
  local cwd="$1" entry share root
  for entry in ${BW_REPO_ROOTS:-}; do
    share="${entry%%=*}"; root="${entry#*=}"
    if [ "$cwd" = "$root" ] || [ "$cwd" = "$(realpath "$root" 2>/dev/null)" ]; then
      printf '%s' "$share"; return 0
    fi
  done
  case "$cwd" in /mnt/user/*) printf '%s' "${cwd##*/}"; return 0 ;; esac
  return 1
}

# The file a backup process writes its output to, unless that is the nightly log
# backup.sh shares between repos. A seed, or a set with a script of its own,
# writes to a file of its own, and only that file holds its progress: the shared
# log's last progress line belongs to whichever repo ran there last. The archive's
# Google seed read "99.9%, 1 s left" on 2026-12-08 while it was at 65%, because
# the 02:30 Dropbox run of the same repo had ended at 99.9%.
own_output() {
  local f
  f=$(readlink "/proc/$1/fd/1" 2>/dev/null) || return 1
  [ -f "$f" ] || return 1
  case "${f##*/}" in backup-*.log) return 1 ;; esac
  printf '%s' "$f"
}

# A repo whose backup runs from its own script and logs elsewhere (BW_REPO_LOGS).
repo_log() {
  local entry
  for entry in ${BW_REPO_LOGS:-}; do
    [ "${entry%%=*}" = "$1" ] && { printf '%s' "${entry#*=}"; return 0; }
  done
  return 1
}

storage_for_repo() {
  local wanted="$1" entry
  for entry in ${BW_SETS:-}; do
    [ "${entry%%:*}" = "$wanted" ] || continue
    printf '%s' "${entry#*:}" | cut -d, -f1
    return
  done
}

# /var/local/emhttp is a RAM filesystem, so the coverage file is lost on every
# reboot and its own cron only fires at 00:05/06:05/12:05/18:05 - leaving the
# dashboard matrix blank for up to 6h. Since this script runs every minute,
# rebuild the coverage file here if it is missing. Backgrounded because a
# coverage pass hits three clouds and takes 40-120s.
COV=/var/local/emhttp/duplicacy-coverage.ini
if [ ! -f "$COV" ] && ! pgrep -f "[d]uplicacy-coverage.sh" >/dev/null; then
  /boot/config/plugins/backup-widget/scripts/duplicacy-coverage.sh >/dev/null 2>&1 &
fi

# Is a backup running? Identify the repo from the process working directory.
for p in $(pgrep -f "duplicacy backup" 2>/dev/null); do
  cwd=$(readlink "/proc/$p/cwd" 2>/dev/null)
  if repo=$(repo_for_cwd "$cwd"); then
    status="running"
    storage=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | sed -nE 's/.*-storage ([^ ]+).*/\1/p')
    [ -n "$storage" ] || storage=$(storage_for_repo "$repo")
    own=$(own_output "$p") || own=""
    break
  fi
  repo=""
done

# Most recent progress line from whichever log was touched last
# A seed that runs for days writes one log which never carries today's date, so
# the date-suffixed glob alone can never see it and the tile falls back to
# whichever nightly repo finished last - that is how "family-archive 97%" was
# really appdata finishing. Consider the undated backup-*.log files too and let
# mtime decide, which is what "most recently touched" was always meant to mean.
# shellcheck disable=SC2012  # backup-YYYY-MM-DD.log style names only
newest=$(ls -t "$D"/logs/*-"$(date +%F)".log "$D"/logs/backup-*.log 2>/dev/null | head -1)
[ -n "$newest" ] || newest="$LOG"
if [ "$status" = "running" ] && { [ -n "$own" ] || { own=$(repo_log "$repo") && [ -f "$own" ]; }; }; then
  # One repo per log, so its last progress line is simply its own.
  line=$(tail -n 20 "$own" | grep -E "(Uploaded|Skipped) chunk" | tail -1)
  if [ -n "$line" ]; then
    speed=$(echo "$line" | grep -oE '[0-9.]+[KMG]B/s' | tail -1)
    pct=$(echo "$line" | grep -oE '[0-9.]+%' | tail -1)
    eta=$(echo "$line" | sed -nE 's/.*B\/s ([0-9a-zA-Z: ]+) [0-9.]+%.*/\1/p')
  else
    eta="scanning"
  fi
elif [ -f "$newest" ]; then
  # backup.sh appends every repo to one log in sequence, and progress lines do
  # not name their repo. So a progress line is only valid for the repo we
  # detected from the process CWD if no NEW repo has started since that line.
  # "Storage set to" marks a repo starting. Without this check the tile showed
  # "videos 99.9%" while 99.9% was really raw-photos finishing (2026-07-28).
  prog_ln=$(grep -nE "(Uploaded|Skipped) chunk" "$newest" 2>/dev/null | tail -1 | cut -d: -f1)
  start_ln=$(grep -n "Storage set to" "$newest" 2>/dev/null | tail -1 | cut -d: -f1)
  if [ -n "$prog_ln" ] && { [ -z "$start_ln" ] || [ "$start_ln" -lt "$prog_ln" ]; }; then
    line=$(sed -n "${prog_ln}p" "$newest")
    speed=$(echo "$line" | grep -oE '[0-9.]+[KMG]B/s' | tail -1)
    pct=$(echo "$line" | grep -oE '[0-9.]+%' | tail -1)
    eta=$(echo "$line" | sed -nE 's/.*B\/s ([0-9a-zA-Z: ]+) [0-9.]+%.*/\1/p')
  elif [ "$status" = "running" ]; then
    # Repo has started but not yet reported progress (scanning, listing chunks).
    eta="scanning"
  fi
fi

# Last successful full run
last_ok="never"
if [ -s "$D/logs/history.log" ]; then
  last_ok=$(date -r "$D/logs/history.log" "+%d %b %H:%M" 2>/dev/null || echo "unknown")
fi

# Repos finished today, de-duplicated, newest revision only
done_today=$(grep -hoE "Backup for /mnt/user/[a-z-]+ at revision [0-9]+ completed" \
  "$D/logs/backup-$(date +%F).log" "$PLOG" 2>/dev/null \
  | sed -E 's|Backup for /mnt/user/||; s| at revision | r|; s| completed||' \
  | awk '{a[$1]=$2} END {for (k in a) printf "%s %s  ", k, a[k]}')

{
  echo "status=\"$status\""
  echo "repo=\"$repo\""
  echo "storage=\"$storage\""
# Nothing is running, so any percentage still sitting in these variables belongs
# to a finished run and describes nothing current. Publishing it is what made the
# tile read "family-archive 97%, ETA 00:00:01" for days after the seed had ended.
if [ "$status" = "idle" ]; then pct=""; speed=""; eta=""; fi
  echo "pct=\"$pct\""
  echo "speed=\"$speed\""
  echo "eta=\"$eta\""
  echo "last_ok=\"$last_ok\""
  echo "done_today=\"$done_today\""
  echo "updated=\"$(date '+%H:%M')\""
} > "$TMP" && mv "$TMP" "$OUT"
