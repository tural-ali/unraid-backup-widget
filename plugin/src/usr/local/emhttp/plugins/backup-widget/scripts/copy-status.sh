#!/bin/bash
# copy-status.sh - one status per backup copy, for the dashboard tile.
#
# Writes /var/local/emhttp/backup-copies.json every minute (cron). The tile is a
# grid of datasets by backup type, one dot per copy:
#
#   versioned   Duplicacy revisions on Google Drive
#   mirror      rclone sync from Unraid to a Dropbox account, deletions follow
#   upload      the photos-only Amazon Photos uploader
#
# Read-only, local and cheap: no cloud calls. Each copy is judged from the job's
# own evidence on this box:
#   - running   the job's lock file is held (fuser, never flock: taking the lock
#               could make a starting run skip), a duplicacy process working on
#               the repository and storage, or the Amazon uploader container
#   - last good Duplicacy: the newer of the revision list on the storage (the
#               6-hourly coverage check) and Duplicacy's local snapshot cache,
#               which gains a file the moment a backup finishes; rclone: the
#               job's own "completed" / "<set> synced" log lines; Amazon: the
#               uploader's accepted-session marker
#   - failed    a "FAILED:" line after the last success in the job's own log
#   - overdue   the last good copy is older than the job's schedule allows
#
# A dry run never counts, as a success or a failure.
#
# Destinations come from the jobs' own configuration: each rclone script's
# REMOTE/BASE default names the remote, and Duplicacy's preferences name the
# storage. Free space and account names come from cloud-quota.sh (hourly).
set -u
export LC_ALL=C

CONF=/boot/config/plugins/backup-widget/config
[ -f "$CONF" ] && . "$CONF"
: "${DUP_DIR:=/mnt/user/appdata/duplicacy}"
: "${BW_STORAGE_G:=gdrive}"
OUT=${BW_COPIES_OUT:-/var/local/emhttp/backup-copies.json}
COV=/var/local/emhttp/duplicacy-coverage.ini
LOGS=$DUP_DIR/logs
PREFS=$DUP_DIR/prefs
AP=/mnt/user/appdata/amazon-photos
now=$(date +%s)
year=$(date +%Y)
H=3600

# ---------------------------------------------------------------- helpers ---

busy() { [ -e "$1" ] && fuser -s "$1" 2>/dev/null; }

# "rev epoch" for Google Drive from the coverage check, e.g. g:r96@09/12 02:31
cov_g() {
  local line f e
  line=$(sed -n "s/^cov_$1=\"\(.*\)\"$/\1/p" "$COV" 2>/dev/null)
  f=$(printf '%s' "$line" | tr '|' '\n' | sed -n 's/^g:r\([0-9]*\)@\([0-9]*\)\/\([0-9]*\) \([0-9:]*\)$/\1 \2 \3 \4/p' | head -1)
  [ -n "$f" ] || { echo "0 0"; return; }
  set -- $f
  e=$(date -d "$year-$3-$2 $4" +%s 2>/dev/null || echo 0)
  [ "$e" -gt $((now + 86400)) ] && e=$(date -d "$((year - 1))-$3-$2 $4" +%s 2>/dev/null || echo 0)
  echo "$1 $e"
}

# "rev epoch" of the newest revision in Duplicacy's local snapshot cache
cache_g() {
  local dir="$PREFS/$1/cache/$BW_STORAGE_G/snapshots/$2" n
  n=$(ls "$dir" 2>/dev/null | grep -E '^[0-9]+$' | sort -n | tail -1)
  [ -n "$n" ] || { echo "0 0"; return; }
  echo "$n $(date -r "$dir/$n" +%s 2>/dev/null || echo 0)"
}

# Last good versioned backup on Google Drive: the cache wins only when it holds
# a newer revision than the last coverage pass saw (the hourly Paperless run).
versioned_ok() {  # coverage-key prefs-dir snapshot-id
  local cr ce kr ke
  read -r cr ce < <(cov_g "$1")
  read -r kr ke < <(cache_g "$2" "$3")
  if [ "$kr" -gt "$cr" ]; then echo "$ke"; else echo "$ce"; fi
}

# Progress of a running duplicacy from its own output, e.g.
#   Uploaded chunk 6 size 9834279, 5.14MB/s 00:00:01 99.9%
dup_progress() {  # pid -> "pct eta_seconds bytes_per_second"
  local f line pct eta days hms speed
  f=$(readlink "/proc/$1/fd/1" 2>/dev/null)
  [ -f "$f" ] || { echo "- - -"; return; }
  line=$(tail -n 40 "$f" 2>/dev/null | grep -E "(Uploaded|Skipped) chunk" | tail -1)
  [ -n "$line" ] || { echo "- - -"; return; }
  pct=$(printf '%s' "$line" | grep -oE '[0-9.]+%$' | tr -d %)
  speed=$(printf '%s' "$line" | grep -oE '[0-9.]+[KMG]?B/s' | tail -1 | awk '{
    v = $0 + 0; m = 1
    if ($0 ~ /KB/) m = 1024; else if ($0 ~ /MB/) m = 1048576; else if ($0 ~ /GB/) m = 1073741824
    printf "%.0f", v * m }')
  days=$(printf '%s' "$line" | sed -nE 's/.*B\/s ([0-9]+) days? .*/\1/p')
  hms=$(printf '%s' "$line" | sed -nE 's/.*B\/s (.* )?([0-9]+:[0-9]{2}:[0-9]{2}) [0-9.]+%$/\2/p')
  eta=-
  if [ -n "$hms" ]; then
    IFS=: read -r h mi s <<< "$hms"
    eta=$(( ${days:-0} * 86400 + 10#$h * 3600 + 10#$mi * 60 + 10#$s ))
  fi
  echo "${pct:--} $eta ${speed:--}"
}

# The last rclone stats line of a run, e.g.
#   NOTICE:   187.882 GiB / 703.284 GiB, 27%, 16.583 MiB/s, ETA 8h50m26s (xfr#...)
rclone_progress() {  # out-file -> "pct done_bytes total_bytes eta_seconds bytes_per_second"
  local line
  line=$(grep -E 'NOTICE: +[0-9.]+ [KMGT]?i?B / [0-9.]+ [KMGT]?i?B, [0-9-]+%' "$1" 2>/dev/null | tail -1)
  [ -n "$line" ] || { echo "- - - - -"; return; }
  printf '%s\n' "$line" | awk '
    function bytes(v, u) {
      m = 1
      if (u ~ /^K/) m = 1024; else if (u ~ /^M/) m = 1048576
      else if (u ~ /^G/) m = 1073741824; else if (u ~ /^T/) m = 1099511627776
      return sprintf("%.0f", v * m)
    }
    function secs(s,  t, n, u) {
      if (s == "-" || s == "") return "-"
      t = 0
      while (match(s, /^[0-9]+[ywdhms]/)) {
        n = substr(s, 1, RLENGTH - 1) + 0
        u = substr(s, RLENGTH, 1)
        t += n * (u == "y" ? 31536000 : u == "w" ? 604800 : u == "d" ? 86400 : u == "h" ? 3600 : u == "m" ? 60 : 1)
        s = substr(s, RLENGTH + 1)
      }
      return t
    }
    {
      sub(/.*NOTICE: +/, "")
      split($0, p, ", ")
      split(p[1], a, " ")            # 187.882 GiB / 703.284 GiB
      pct = p[2]; sub(/%/, "", pct)
      eta = p[4]; sub(/^ETA /, "", eta); sub(/ .*/, "", eta)
      split(p[3], sp, " ")            # 16.583 MiB/s
      su = sp[2]; sub(/\/s$/, "", su)
      printf "%s %s %s %s %s\n", (pct == "-" ? "-" : pct), bytes(a[1], a[2]), bytes(a[4], a[5]), secs(eta), bytes(sp[1], su)
    }'
}

# Successes and failures per target from a job's own dated logs.
# Lines look like "YYYY-MM-DD HH:MM:SS <text>". A run starts at a line matching
# START; a run whose start line says "(dry run)" is ignored entirely.
#   OK  regex whose match marks success. "set:" prefixes are per set: a line
#       "paperless synced" marks the paperless target only.
# Prints "target last_ok last_fail fail_message" lines; target "all" for jobs
# with a single target.
job_events() {  # glob start-regex ok-regex sets...
  local glob=$1 start=$2 ok=$3; shift 3
  # shellcheck disable=SC2086
  ls $glob 2>/dev/null | sort | tail -n 21 | xargs -r cat 2>/dev/null | awk -v start="$start" -v ok="$ok" -v sets="$*" '
    BEGIN { n = split(sets, S, " "); if (n == 0) { n = 1; S[1] = "all" } }
    function ts(  d, t) {
      if ($0 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} /) return 0
      d = substr($0, 1, 10); t = substr($0, 12, 8)
      gsub(/-/, " ", d); gsub(/:/, " ", t)
      return mktime(d " " t)
    }
    {
      e = ts(); if (!e) next
      text = substr($0, 21)
      if (text ~ start) { dry = (text ~ /\(dry run\)/); delete synced; next }
      if (dry) next
      if (text ~ /^FAILED: /) {
        msg = substr(text, 9)
        hit = 0
        for (i = 1; i <= n; i++) if (index(msg, S[i] ": ") == 1) { F[S[i]] = e; M[S[i]] = substr(msg, length(S[i]) + 3); hit = 1 }
        if (!hit) for (i = 1; i <= n; i++) if (!(S[i] in synced)) { F[S[i]] = e; M[S[i]] = msg }
        next
      }
      if (n > 1) {
        for (i = 1; i <= n; i++) if (text ~ ("^" S[i] " synced")) { O[S[i]] = e; synced[S[i]] = 1 }
      }
      if (text ~ ok) for (i = 1; i <= n; i++) O[S[i]] = e
    }
    END { for (i = 1; i <= n; i++) printf "%s\t%d\t%d\t%s\n", S[i], O[S[i]], F[S[i]], M[S[i]] }'
}

# The remote an rclone script syncs to, from its own default, e.g.
#   REMOTE=${ADC_REMOTE:-dropbox2:Tower/family-archive}  ->  dropbox2:Tower/family-archive
script_remote() {  # script var
  sed -nE "s/^$2=\\$\\{[A-Z_]+:-([^}]*)\\}.*/\\1/p" "$1" 2>/dev/null | head -1
}
# Destination key used by cloud-quota.sh for a remote name.
dest_key() {
  case "${1%%:*}" in
    Gdrive|gdrive) echo g ;;
    dropbox) echo d ;;
    dropbox2) echo d2 ;;
    *) echo "" ;;
  esac
}

# ------------------------------------------------------ running duplicacy ---

# repo root -> repo key, from BW_REPO_ROOTS plus /mnt/user/<share>
repo_of_cwd() {
  local entry
  for entry in ${BW_REPO_ROOTS:-}; do
    [ "$1" = "${entry#*=}" ] && { echo "${entry%%=*}"; return; }
  done
  case "$1" in /mnt/user/*) echo "${1##*/}" ;; esac
}
declare -A PREFDIR=([family-archive]=videos [paperless]=paperless [appdata]=appdata [immich]=immich-dropbox [immich-media]=immich-media)
declare -A DRUN=()   # repo -> "pct eta speed"
for p in $(pgrep -f "duplicacy backup" 2>/dev/null); do
  exe=$(readlink "/proc/$p/exe" 2>/dev/null)
  [ "${exe##*/}" = duplicacy ] || continue
  repo=$(repo_of_cwd "$(readlink "/proc/$p/cwd" 2>/dev/null)")
  [ -n "$repo" ] || continue
  st=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | sed -nE 's/.* -storage ([^ ]+).*/\1/p')
  if [ -z "$st" ] && [ -n "${PREFDIR[$repo]:-}" ]; then
    st=$(jq -r '.[0].name // empty' "$PREFS/${PREFDIR[$repo]}/preferences" 2>/dev/null)
  fi
  [ "$st" = "$BW_STORAGE_G" ] || continue
  DRUN[$repo]=$(dup_progress "$p")
done

# --------------------------------------------------------------- cells ------

CELLS=()   # JSON objects, one per copy

# cell id state dest last_ok first pct done total eta speed alerts-json [parts-json]
emit() {
  CELLS+=("$(jq -cn --arg id "$1" --arg state "$2" --arg dest "$3" --argjson last_ok "${4:-0}" \
    --argjson first "${5:-false}" --arg pct "$6" --arg dn "$7" --arg total "$8" --arg eta "$9" \
    --arg speed "${10}" --argjson alerts "${11:-[]}" --argjson parts "${12:-null}" --arg tool "${13:-}" '
    def num: if . == "-" or . == "" then null else tonumber end;
    {id: $id, state: $state, dest: $dest, last_ok: $last_ok, first: $first, tool: $tool,
     run: (if $state == "running" then {pct: ($pct|num), done: ($dn|num), total: ($total|num),
           eta: ($eta|num), speed: ($speed|num)} else null end),
     alerts: $alerts, parts: $parts}')")
}

age_alert() {  # last_ok max_hours what -> alert text or nothing
  local age=$(( now - $1 ))
  [ "$1" -gt 0 ] || return
  if [ "$age" -gt $(( $2 * H )) ]; then
    local h=$(( age / H ))
    if [ "$h" -ge 48 ]; then echo "The last good $3 is $(( h / 24 )) days old."
    else echo "The last good $3 is $h hours old."; fi
  fi
}

# One versioned part (a Duplicacy set on Google Drive).
# Prints "state last_ok pct eta speed<TAB>alert"
versioned_part() {  # repo cov-key snapshot-id max-hours fail-text-fn
  local repo=$1 last state alert="" pct=- eta=- speed=-
  last=$(versioned_ok "$2" "${PREFDIR[$repo]}" "$3")
  if [ -n "${DRUN[$repo]:-}" ]; then
    state=running; read -r pct eta speed <<< "${DRUN[$repo]}"
  else
    alert=$5
    [ -n "$alert" ] || alert=$(age_alert "$last" "$4" "backup")
    if [ "$last" -eq 0 ] && [ -z "$alert" ]; then alert="No backup has finished yet."; fi
    state=ok; [ -n "$alert" ] && state=attention
  fi
  printf '%s %s %s %s %s\t%s\n' "$state" "$last" "$pct" "$eta" "$speed" "$alert"
}

# A FAILED after the last success in a timestamped job log, as alert text.
fail_after_ok() {  # glob start ok
  local t o f m
  IFS=$'\t' read -r t o f m < <(job_events "$1" "$2" "$3")
  if [ "${f:-0}" -gt "${o:-0}" ]; then printf 'Failed %s: %s' "$(date -d "@$f" '+%-d %b %H:%M')" "$m"; fi
}

alerts_json() { printf '%s\n' "$@" | jq -R . | jq -sc 'map(select(length > 0))'; }

tool_dup="Duplicacy, versioned and encrypted"

# Camera archive, versioned ----------------------------------------------------
IFS=$'\t' read -r head alert < <(versioned_part family-archive family_archive tower-family-archive 30 \
  "$(fail_after_ok "$LOGS/archive-gdrive-20??-??-??.log" '^=== camera archive to Google Drive .* started' '^=== camera archive to Google Drive .* completed')")
read -r state last pct eta speed <<< "$head"
first=false; [ "$state" = running ] && [ ! -f /mnt/user/appdata/archive-gdrive-backup/SEEDED ] && first=true
emit archive.versioned "$state" g "$last" "$first" "$pct" - - "$eta" "$speed" "$(alerts_json "$alert")" null "$tool_dup"

# Immich, versioned: media originals AND a matching database backup ------------
# The database set's log has no leading timestamps; its run lines end in date(1)
# output, so it is read here rather than by job_events.
immich_db_fail() {
  local f
  f=$(ls "$LOGS"/immich-20??-??-??.log 2>/dev/null | sort | tail -n 7 | xargs -r cat 2>/dev/null | awk -v g="$BW_STORAGE_G" '
    function when(s,  a, mon) {
      if (!match(s, /[A-Z][a-z][a-z] +[0-9]+ [0-9]+:[0-9]+:[0-9]+ [A-Z]+ [0-9]+/)) return 0
      split(substr(s, RSTART, RLENGTH), a, / +/)
      mon = index("JanFebMarAprMayJunJulAugSepOctNovDec", a[1]); mon = (mon + 2) / 3
      split(a[3], t, ":")
      return mktime(a[5] " " mon " " a[2] " " t[1] " " t[2] " " t[3])
    }
    /^=== Immich state backup completed/ { ok = when($0) }
    $0 ~ ("^=== " g " backup FAILED") { f = when($0); m = "the Google Drive upload failed" }
    /^=== Immich backup ABORTED/ { f = when($0); m = $0; sub(/^=== Immich backup ABORTED [^:]*: */, "", m); sub(/ ===$/, "", m) }
    END { if (f > ok) printf "Failed %s: %s", strftime("%-d %b %H:%M", f), m }')
  printf '%s' "$f"
}
IFS=$'\t' read -r mhead malert < <(versioned_part immich-media immich_media tower-immich-media 30 \
  "$(fail_after_ok "$LOGS/immich-media-20??-??-??.log" '^=== Immich media backup .* started' '^=== Immich media backup .* completed')")
IFS=$'\t' read -r dhead dalert < <(versioned_part immich immich tower-immich 30 "$(immich_db_fail)")
read -r mstate mlast mpct meta mspeed <<< "$mhead"
read -r dstate dlast dpct deta dspeed <<< "$dhead"
last=$mlast; [ "$dlast" -lt "$last" ] && last=$dlast
if [ "$mstate" = running ]; then state=running; pct=$mpct; eta=$meta; speed=$mspeed
elif [ "$dstate" = running ]; then state=running; pct=$dpct; eta=$deta; speed=$dspeed
elif [ "$mstate" = attention ] || [ "$dstate" = attention ]; then state=attention; pct=-; eta=-; speed=-
else state=ok; pct=-; eta=-; speed=-; fi
first=false; [ "$state" = running ] && [ "$last" -eq 0 ] && first=true
parts=$(jq -cn --arg ms "$mstate" --argjson ml "$mlast" --arg ds "$dstate" --argjson dl "$dlast" \
  '[{name: "Media", state: $ms, last_ok: $ml}, {name: "Database", state: $ds, last_ok: $dl}]')
emit immich.versioned "$state" g "$last" "$first" "$pct" - - "$eta" "$speed" \
  "$(alerts_json "${malert:+Media: $malert}" "${dalert:+Database: $dalert}")" "$parts" "$tool_dup, media and database"

# Paperless and appdata, versioned ----------------------------------------------
IFS=$'\t' read -r head alert < <(versioned_part paperless paperless tower-paperless 4 "")
read -r state last pct eta speed <<< "$head"
emit paperless.versioned "$state" g "$last" false "$pct" - - "$eta" "$speed" "$(alerts_json "$alert")" null "$tool_dup, hourly"
IFS=$'\t' read -r head alert < <(versioned_part appdata appdata tower-appdata 30 "")
read -r state last pct eta speed <<< "$head"
emit appdata.versioned "$state" g "$last" false "$pct" - - "$eta" "$speed" "$(alerts_json "$alert")" null "$tool_dup"

# 1-way mirrors (rclone sync, Unraid to Dropbox) ---------------------------------
tool_mirror="rclone sync, Unraid to the cloud, deletions follow"

# mirror id script lock home logglob out start ok set max-hours [extra-alert]
mirror() {
  local id=$1 script=$2 lock=$3 home=$4 glob=$5 out=$6 start=$7 ok=$8 set=$9 maxh=${10} extra=${11:-}
  local remote dest t o f m state alert="" last first=false pct=- dn=- total=- eta=- speed=-
  remote=$(script_remote "$script" REMOTE); [ -n "$remote" ] || remote=$(script_remote "$script" BASE)
  dest=$(dest_key "$remote")
  # shellcheck disable=SC2086
  # A job that syncs several sets in one run is parsed with all of them, so a
  # "paperless synced" line still counts while appdata is the set asked about.
  IFS=$'\t' read -r t o f m < <(job_events "$glob" "$start" "$ok" ${set:+$PLAIN_SETS} | grep "^${set:-all}	")
  last=${o:-0}
  if [ -n "$home" ] && [ -s "$home/last-success" ]; then
    local ls; ls=$(head -c 20 "$home/last-success" | tr -dc 0-9)
    [ -n "$ls" ] && [ "$ls" -gt "$last" ] && last=$ls
  fi
  if busy "$lock" && { [ -z "$set" ] || [ "$(running_set)" = "$set" ]; }; then
    state=running
    read -r pct dn total eta speed < <(rclone_progress "$out")
    [ "$last" -eq 0 ] && first=true
  else
    if [ "${f:-0}" -gt "$last" ]; then
      alert="Failed $(date -d "@$f" '+%-d %b %H:%M'): $m"
    elif [ "$last" -eq 0 ]; then
      alert="No copy has been made yet."
    else
      alert=$(age_alert "$last" "$maxh" "copy")
    fi
    [ -n "$extra" ] && [ -z "$alert" ] && alert=$extra
    state=ok; [ -n "$alert" ] && state=attention
  fi
  emit "$id" "$state" "$dest" "$last" "$first" "$pct" "$dn" "$total" "$eta" "$speed" "$(alerts_json "$alert")" null "$tool_mirror"
}

# dropbox-plain-copy.sh syncs paperless, then appdata, in one run.
PLAIN_LOG_GLOB="$LOGS/dropbox-plain-copy-20??-??-??.log"
PLAIN_SETS="paperless appdata"
running_set() {
  local block
  block=$(ls $PLAIN_LOG_GLOB 2>/dev/null | sort | tail -n 2 | xargs -r cat 2>/dev/null \
    | awk '/=== plain copy .* started/ { b = "" } { b = b "\n" $0 } END { print b }')
  if printf '%s' "$block" | grep -q " paperless synced"; then echo appdata; else echo paperless; fi
}

D=$DUP_DIR
mirror archive.mirror "$D/archive-dropbox2-copy.sh" /var/run/archive-dropbox2-copy.lock \
  /mnt/user/appdata/archive-dropbox2-copy "$LOGS/archive-dropbox2-copy-20??-??-??.log" \
  "$LOGS/archive-dropbox2-copy-last-run.out" '^=== camera archive copy to Dropbox 2 started' \
  '^=== camera archive copy to Dropbox 2 completed' "" 30
mirror immich.mirror "$D/immich-dropbox-copy.sh" /var/run/immich-dropbox-copy.lock \
  /mnt/user/appdata/immich-dropbox-copy "$LOGS/immich-dropbox-20??-??-??.log" \
  "$LOGS/immich-dropbox-last-run.out" '^=== Immich copy to Dropbox started' \
  '^=== Immich copy to Dropbox completed' "" 30
mirror paperless.mirror "$D/dropbox-plain-copy.sh" /var/run/dropbox-plain-copy.lock "" "$PLAIN_LOG_GLOB" \
  "$LOGS/dropbox-plain-copy-last-run.out" '^=== plain copy .* started' '^=== plain copy .* completed' paperless 30
mirror appdata.mirror "$D/dropbox-plain-copy.sh" /var/run/dropbox-plain-copy.lock "" "$PLAIN_LOG_GLOB" \
  "$LOGS/dropbox-plain-copy-last-run.out" '^=== plain copy .* started' '^=== plain copy .* completed' appdata 30

# 1-way upload (Amazon Photos, photos only) ----------------------------------------
tool_upload="Amazon Photos uploader, photos only"
AP_DB=$AP/state/ledger.db
ap_ok=$(date -r "$AP/state/last-upload-ok" +%s 2>/dev/null || echo 0)
ap_running=""
if docker ps --filter name='^amazon-photos-sync$' --format '{{.Names}}' 2>/dev/null | grep -q .; then
  if docker inspect -f '{{join .Args " "}}' amazon-photos-sync 2>/dev/null | grep -q -- '--list'; then ap_running=immich
  else ap_running=archive; fi
fi
ap_checked=$(grep -E ' INFO [0-9]+ files, ' "$AP/state/upload.log" 2>/dev/null | tail -1 | sed -nE 's/.* INFO ([0-9]+) files, .*/\1/p')
ap_exp=$(sed -n 's/^AP_COOKIES_EXPIRES=//p' "$AP/.env" 2>/dev/null | head -1)
ap_exp_e=$( [ -n "$ap_exp" ] && date -d "$ap_exp" +%s 2>/dev/null || echo 0)
upload() {  # id where eligible
  local id=$1 where=$2 eligible=$3 state alert="" problems pct=- dn=- total=-
  problems=$(sqlite3 -readonly "$AP_DB" "SELECT count(*) FROM files WHERE status NOT IN ('uploaded','exists') AND $where" 2>/dev/null || echo 0)
  if [ "$ap_running" = "${id%%.*}" ]; then
    state=running
    if [ -n "$ap_checked" ] && [ "${eligible:-0}" -gt 0 ]; then
      dn=$ap_checked; total=$eligible
      pct=$(awk -v a="$ap_checked" -v b="$eligible" 'BEGIN { p = a * 100 / b; if (p > 100) p = 100; printf "%.1f", p }')
    fi
  else
    if [ "$ap_ok" -eq 0 ]; then alert="No upload session has been accepted yet."
    else alert=$(age_alert "$ap_ok" 30 "upload session"); fi
    if [ -z "$alert" ] && [ "${problems:-0}" -gt 0 ]; then alert="$problems photos failed to upload; the next run retries them."; fi
    if [ -z "$alert" ] && [ "$ap_exp_e" -gt 0 ] && [ $((ap_exp_e - now)) -lt $((7 * 86400)) ]; then
      alert="The Amazon sign-in expires $(date -d "@$ap_exp_e" '+%-d %b'); renew it."
    fi
    if [ -z "$alert" ] && [ "${id%%.*}" = immich ]; then
      local ll; ll=$(tail -n 1 "$AP/state/immich-list.log" 2>/dev/null)
      case "$ll" in *"Immich photos listed"*|"") ;; *) alert="The Immich photo list could not be built: ${ll#* * }" ;; esac
    fi
    state=ok; [ -n "$alert" ] && state=attention
  fi
  emit "$id" "$state" a "$ap_ok" false "$pct" "$dn" "$total" - - "$(alerts_json "$alert")" null "$tool_upload"
}
if [ -f "$AP_DB" ]; then
  upload archive.upload "rel NOT LIKE 'immich/%'" "$(jq -r '.photos.eligible // 0' "$AP/state/status.json" 2>/dev/null)"
  upload immich.upload "rel LIKE 'immich/%'" "$(grep -c . "$AP/state/immich-list.tsv" 2>/dev/null || echo 0)"
fi

# -------------------------------------------------------------- output -----

tld=$(sed -n 's/^AP_TLD=//p' "$AP/.env" 2>/dev/null | head -1 | tr -dc 'a-z.')
tmp=$OUT.tmp
printf '%s\n' "${CELLS[@]}" | jq -s --argjson updated "$now" --arg tld "${tld:-}" \
  '{updated: $updated, amazon_site: (if $tld == "" then null else "amazon." + $tld end), cells: (map({(.id): del(.id)}) | add)}' \
  > "$tmp" && mv -f "$tmp" "$OUT"

# The macOS desktop widget's copy, served tailnet-only by `tailscale serve` from
# its own directory (nothing else lives there). Adds destination names and free
# space from cloud-quota.ini; leaves out account emails and alert-free noise.
WDIR=${BW_WIDGET_DIR:-/var/local/backup-status}
if [ -s "$OUT" ] && mkdir -p "$WDIR"; then
  qfree() { sed -n "s/^q_$1_free=\"\([0-9]*\)\"$/\1/p" /var/local/emhttp/cloud-quota.ini 2>/dev/null | head -1; }
  jq --arg g "$(qfree g)" --arg d "$(qfree d)" --arg d2 "$(qfree d2)" '
    def n: if . == "" then null else tonumber end;
    {version: 1, updated,
     rows: [{id: "archive", name: "Camera archive"}, {id: "immich", name: "Immich"},
            {id: "paperless", name: "Paperless"}, {id: "appdata", name: "Appdata"}],
     dests: {g: {name: "Google Drive", free: ($g|n)}, d: {name: "Dropbox 1", free: ($d|n)},
             d2: {name: "Dropbox 2", free: ($d2|n)}, a: {name: "Amazon Photos", free: null}},
     cells: (.cells | with_entries(.value |= {state, dest, last_ok, run, alerts, tool}))}' \
    "$OUT" > "$WDIR/widget.json.tmp" && chmod 644 "$WDIR/widget.json.tmp" && mv -f "$WDIR/widget.json.tmp" "$WDIR/widget.json"
fi
