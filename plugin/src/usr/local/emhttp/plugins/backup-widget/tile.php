<?PHP
/* The dashboard tile: datasets by backup type, one status dot per copy.
 *
 * Data comes from /var/local/emhttp/backup-copies.json (copy-status.sh, every
 * minute) and cloud-quota.ini (cloud-quota.sh, hourly). Nothing here shells out
 * or calls a cloud; the tile and its 15 s poll render through bw_tile_body().
 *
 * Every function is prefixed bw_tile_ and defined once: .page files share
 * Unraid's dashboard scope, so a stray global can blank the whole dashboard.
 *
 * Output must stay well-formed XML (the dashboard splices the tile into its own
 * table, and the deploy check parses it): attributes quoted, boolean attributes
 * written out (hidden='hidden'), text through bw_tile_h().
 */

if (!function_exists('bw_tile_body')) {

define('BW_TILE_COPIES', '/var/local/emhttp/backup-copies.json');
define('BW_TILE_QUOTA', '/var/local/emhttp/cloud-quota.ini');
define('BW_TILE_STALE', 600);   // s: older than this, no dot can claim success

function bw_tile_h($s) { return htmlspecialchars((string)$s, ENT_QUOTES | ENT_XML1, 'UTF-8'); }

function bw_tile_rows() {
  return [
    'archive'   => 'Camera archive',
    'immich'    => 'Immich',
    'paperless' => 'Paperless',
    'appdata'   => 'Appdata',
  ];
}

function bw_tile_cols() {
  return [
    'versioned' => ['label' => 'Versioned',     'aria' => 'versioned'],
    'mirror'    => ['label' => '1-way mirror',  'aria' => '1-way mirror'],
    'upload'    => ['label' => '1-way upload',  'aria' => '1-way upload'],
  ];
}

/* Column icons: one stroke weight, one visible height (16 px of a 24 px box). */
function bw_tile_icon($col) {
  $a = "fill='none' stroke='currentColor' stroke-width='1.6' stroke-linecap='round' stroke-linejoin='round' aria-hidden='true' focusable='false'";
  switch ($col) {
    case 'versioned':   // history clock: a circle that ends in an arrowhead, hands inside
      return "<svg class='bw2-ic' width='24' height='24' viewBox='0 0 24 24' $a>"
        . "<path d='M4.6 9.2A8 8 0 1 1 4 12'/><path d='M4.2 5.2v4.2h4.2'/><path d='M12 7.6V12l3 1.8'/></svg>";
    case 'mirror':      // folder, one arrow to the right, folder
      return "<svg class='bw2-ic' width='50' height='24' viewBox='0 0 50 24' $a>"
        . "<path d='M1.5 4h5.2l2 2.2h9.8V20h-17z'/><path d='M21.5 12h7'/><path d='M26 9.4 28.6 12 26 14.6'/>"
        . "<path d='M31.5 4h5.2l2 2.2h9.8V20h-17z'/></svg>";
    default:            // cloud with an upward arrow
      return "<svg class='bw2-ic' width='24' height='24' viewBox='0 0 24 24' $a>"
        . "<path d='M8 17.5H6.5a4 4 0 0 1-.4-8 5.5 5.5 0 0 1 10.6-1.2A4.2 4.2 0 0 1 17.5 17.5H16'/>"
        . "<path d='M12 20v-8'/><path d='M9.4 14.4 12 11.8l2.6 2.6'/></svg>";
  }
}

function bw_tile_load() {
  $j = @file_get_contents(BW_TILE_COPIES);
  $d = $j === false ? null : json_decode($j, true);
  if (!is_array($d)) $d = ['updated' => 0, 'cells' => []];
  $q = @parse_ini_file(BW_TILE_QUOTA, false, INI_SCANNER_RAW);
  $d['quota'] = is_array($q) ? $q : [];
  return $d;
}

function bw_tile_bytes($b) {
  if (!is_numeric($b)) return null;
  $b = (float)$b;
  if ($b >= 1e12) return number_format($b / 1e12, 2) . ' TB';
  if ($b >= 1e9)  return number_format($b / 1e9, 2) . ' GB';
  if ($b >= 1e6)  return number_format($b / 1e6, 0) . ' MB';
  return number_format($b / 1e3, 0) . ' KB';
}

/* Transfer speed in decimal units, to match the GB and TB figures beside it. */
function bw_tile_rate($bps) {
  if (!is_numeric($bps) || $bps <= 0) return null;
  $b = (float)$bps;
  if ($b >= 1e9) return number_format($b / 1e9, 2) . ' GB/s';
  if ($b >= 1e6) return number_format($b / 1e6, 1) . ' MB/s';
  return number_format($b / 1e3, 0) . ' KB/s';
}

function bw_tile_when($t) {
  if (!$t) return null;
  $day = date('Y-m-d', $t);
  if ($day === date('Y-m-d')) return 'Today, ' . date('H:i', $t);
  if ($day === date('Y-m-d', strtotime('-1 day'))) return 'Yesterday, ' . date('H:i', $t);
  if (date('Y', $t) === date('Y')) return date('D j M, H:i', $t);
  return date('j M Y, H:i', $t);
}

/* The same moment as a phrase inside a sentence: "yesterday at 04:32". */
function bw_tile_when_phrase($t) {
  if (!$t) return null;
  $day = date('Y-m-d', $t);
  if ($day === date('Y-m-d')) return 'today at ' . date('H:i', $t);
  if ($day === date('Y-m-d', strtotime('-1 day'))) return 'yesterday at ' . date('H:i', $t);
  if (date('Y', $t) === date('Y')) return 'on ' . date('D j M', $t) . ' at ' . date('H:i', $t);
  return 'on ' . date('j M Y', $t) . ' at ' . date('H:i', $t);
}

function bw_tile_left($s) {   // Time Machine's wording: "About 6 hours remaining"
  if (!is_numeric($s)) return null;
  $s = (int)$s;
  if ($s < 60) return 'Less than a minute remaining';
  if ($s < 5400) { $m = (int)round($s / 60); return "About $m minute" . ($m == 1 ? '' : 's') . ' remaining'; }
  if ($s < 129600) { $h = (int)round($s / 3600); return "About $h hours remaining"; }
  $d = (int)round($s / 86400); return "About $d days remaining";
}

/* The tool behind a copy, as a small muted name centred under the
   provider's logo: a quiet detail about how the backup runs, kept out of
   the reading path (destination, space, progress). Picked from the copy's
   tool text, so a tool shows only where it really runs; the full tool
   line stays as its tooltip. The Amazon uploader is our own script. */
function bw_tile_tool_name($tool) {
  $t = strtolower((string)$tool);
  foreach (['duplicacy' => 'Duplicacy', 'rclone' => 'rclone', 'rsync' => 'rsync'] as $k => $name)
    if (strpos($t, $k) !== false) return "<span class='bw2-tool-n' title='" . bw_tile_h($tool) . "'>$name</span>";
  return '';
}

/* Provider logos for the panel's left column, 32 px, XML-safe inline SVG. */
function bw_tile_logo($key) {
  $svg = "<svg class='bw2-logo' width='32' height='32' aria-hidden='true' focusable='false' ";
  switch ($key) {
    case 'g':   // Google Drive
      return $svg . "viewBox='0 0 87.3 78'>"
        . "<path d='m6.6 66.85 3.85 6.65c.8 1.4 1.95 2.5 3.3 3.3l13.75-23.8h-27.5c0 1.55.4 3.1 1.2 4.5z' fill='#0066da'/>"
        . "<path d='m43.65 25-13.75-23.8c-1.35.8-2.5 1.9-3.3 3.3l-25.4 44a9.06 9.06 0 0 0-1.2 4.5h27.5z' fill='#00ac47'/>"
        . "<path d='m73.55 76.8c1.35-.8 2.5-1.9 3.3-3.3l1.6-2.75 7.65-13.25c.8-1.4 1.2-2.95 1.2-4.5h-27.502l5.852 11.5z' fill='#ea4335'/>"
        . "<path d='m43.65 25 13.75-23.8c-1.35-.8-2.9-1.2-4.5-1.2h-18.5c-1.6 0-3.15.45-4.5 1.2z' fill='#00832d'/>"
        . "<path d='m59.8 53h-32.3l-13.75 23.8c1.35.8 2.9 1.2 4.5 1.2h50.8c1.6 0 3.15-.45 4.5-1.2z' fill='#2684fc'/>"
        . "<path d='m73.4 26.5-12.7-22c-.8-1.4-1.95-2.5-3.3-3.3l-13.75 23.8 16.15 28h27.45c0-1.55-.4-3.1-1.2-4.5z' fill='#ffba00'/></svg>";
    case 'd':   // Dropbox (both accounts)
    case 'd2':
      return $svg . "viewBox='0 0 24 24'><path fill='#0061ff' d='M6 1.807 0 5.629l6 3.822 6.001-3.822L6 1.807zM18 1.807l-6 3.822 6 3.822 6-3.822-6-3.822zM0 13.274l6 3.822 6.001-3.822L6 9.452l-6 3.822zM18 9.452l-6 3.822 6 3.822 6-3.822-6-3.822zM6 18.371l6.001 3.822 6-3.822-6-3.822L6 18.371z'/></svg>";
    case 'a':   // Amazon Photos: the Amazon smile
      return $svg . "viewBox='0 0 32 32'><rect width='32' height='32' rx='7' fill='#232f3e'/>"
        . "<path d='M6.5 17.5c5.8 4 13.2 4 19 0' fill='none' stroke='#ff9900' stroke-width='2.4' stroke-linecap='round'/>"
        . "<path d='M22.3 15.6l3.6 1.5-1.2 3.8' fill='none' stroke='#ff9900' stroke-width='2.4' stroke-linecap='round' stroke-linejoin='round'/></svg>";
    default:
      return $svg . "viewBox='0 0 24 24'><circle cx='12' cy='12' r='10' fill='none' stroke='currentColor' stroke-width='1.6'/></svg>";
  }
}

/* Destination name, account and free space, from cloud-quota.ini. */
function bw_tile_dest($key, $d) {
  $q = $d['quota'];
  $names = ['g' => 'Google Drive', 'd' => 'Dropbox 1', 'd2' => 'Dropbox 2', 'a' => 'Amazon Photos'];
  $name = $names[$key] ?? 'Unavailable';
  if ($key === 'a') {
    return [$name, $d['amazon_site'] ?? null, 'Unlimited storage for photos'];
  }
  $acct = $q["q_{$key}_account"] ?? null;
  $free = $q["q_{$key}_free"] ?? null;
  $state = $q["q_{$key}_state"] ?? '';
  $space = is_numeric($free) ? bw_tile_bytes($free) . ' available' : 'Storage left: Unavailable';
  if ($state === 'stale' && is_numeric($free)) {
    $at = (int)($q["q_{$key}_at"] ?? 0);
    $space .= $at ? ' (as of ' . bw_tile_when($at) . ')' : '';
  }
  return [$name, $acct ?: null, $space];
}

function bw_tile_cell($d, $row, $col) {
  $c = $d['cells']["$row.$col"] ?? null;
  if (!is_array($c)) return null;
  // Old data proves nothing: past BW_TILE_STALE no copy may show as successful.
  $age = time() - (int)($d['updated'] ?? 0);
  if ($age > BW_TILE_STALE) {
    $c['state'] = 'attention';
    $c['alerts'] = array_merge(
      [($d['updated'] ? 'Status not updated since ' . bw_tile_when((int)$d['updated']) : 'Status unavailable') . '; the monitor may have stopped.'],
      $c['alerts'] ?? []);
    $c['run'] = null;
  }
  return $c;
}

/* Laid out like a Time Machine destination: logo left; title, free space,
   progress bar and progress lines right. Alerts and the tool line follow. */
function bw_tile_panel($d, $row, $col, $c) {
  $key = $c['dest'] ?? '';
  [$dest, $acct, $space] = bw_tile_dest($key, $d);
  $L = function ($text, $cls = '') { return "<div class='bw2-pn-l$cls'>" . bw_tile_h($text) . "</div>"; };
  $o = "<div class='bw2-pn' data-cell='" . bw_tile_h("$row.$col") . "' hidden='hidden'>"
     . "<div class='bw2-pn-ic'>" . bw_tile_logo($key) . bw_tile_tool_name($c['tool'] ?? '') . "</div><div class='bw2-pn-b'>";
  $o .= "<div class='bw2-pn-t'>" . bw_tile_h($dest . ($acct ? " \u{2013} $acct" : '')) . "</div>";
  $o .= $L($space, ' bw2-pn-dim');

  $run = $c['run'] ?? null;
  $running = ($c['state'] ?? '') === 'running';
  if ($running) {
    $pct = is_array($run) && is_numeric($run['pct'] ?? null) ? max(0, min(100, (float)$run['pct'])) : null;
    if ($pct !== null) {
      $o .= "<div class='bw2-bar' role='progressbar' aria-valuemin='0' aria-valuemax='100' aria-valuenow='"
          . bw_tile_h(round($pct)) . "' aria-label='Copy progress'><i style='width: " . bw_tile_h($pct) . "%'></i></div>";
      $left = bw_tile_left($run['eta'] ?? null);
      $o .= $L(rtrim(rtrim(number_format($pct, 1), '0'), '.') . '% done' . ($left ? " \u{2013} $left" : ''), ' bw2-pn-dim');
      if ($col === 'upload') {
        if (is_numeric($run['done'] ?? null) && is_numeric($run['total'] ?? null))
          $o .= $L(number_format($run['done']) . ' of ' . number_format($run['total']) . ' photos checked', ' bw2-pn-dim');
      } else {
        $dn = bw_tile_bytes($run['done'] ?? null); $tot = bw_tile_bytes($run['total'] ?? null);
        $rate = bw_tile_rate($run['speed'] ?? null);
        if ($dn && $tot) $o .= $L("$dn of $tot copied" . ($rate ? " at $rate" : ''), ' bw2-pn-dim');
        elseif ($rate) $o .= $L("Copying at $rate", ' bw2-pn-dim');
      }
    } else {
      $o .= "<div class='bw2-bar bw2-bar-busy' role='progressbar' aria-label='Copy in progress'><i></i></div>"
          . $L('Backing up, progress Unavailable', ' bw2-pn-dim');
    }
    // A run in progress is not yet a copy: say whether a usable one exists.
    $prev = bw_tile_when_phrase((int)($c['last_ok'] ?? 0));
    $o .= $L($prev ? "Last successful backup $prev" : 'First backup in progress', ' bw2-pn-dim bw2-pn-gap');
  } else {
    // Like Time Machine, the last backup shows when idle; a run shows progress.
    $o .= $L('Last backup: ' . (bw_tile_when((int)($c['last_ok'] ?? 0)) ?? 'None yet'), ' bw2-pn-gap');
    if (!empty($c['parts']) && is_array($c['parts'])) {
      $bits = [];
      foreach ($c['parts'] as $p) $bits[] = ($p['name'] ?? '?') . ' ' . (bw_tile_when((int)($p['last_ok'] ?? 0)) ?? 'none yet');
      $o .= $L(implode(' · ', $bits), ' bw2-pn-dim');
    }
  }
  foreach (($c['alerts'] ?? []) as $a) $o .= $L($a, ' bw2-pn-alert');
  return $o . "</div></div>";
}

function bw_tile_body() {
  // No <table> in here: the dashboard runs .attr('title').md5() on every tbody
  // inside a tile, and a browser gives any inner table an untitled tbody, which
  // threw and blanked the whole dashboard on 2026-12-10. Divs on a CSS grid.
  $d = bw_tile_load();
  $words = ['ok' => 'successful', 'attention' => 'needs attention', 'running' => 'backup running'];
  $o = "<div class='bw2' id='bw2' data-updated='" . bw_tile_h((int)($d['updated'] ?? 0)) . "'>";
  $o .= "<div class='bw2-r bw2-hd'><span></span>";
  foreach (bw_tile_cols() as $k => $col)
    $o .= "<span class='bw2-colh'>" . bw_tile_icon($k) . "<span class='bw2-coll'>" . bw_tile_h($col['label']) . "</span></span>";
  $o .= "</div>";
  foreach (bw_tile_rows() as $row => $title) {
    $o .= "<div class='bw2-r bw2-row'><span class='bw2-rh'>" . bw_tile_h($title) . "</span>";
    $panels = '';
    foreach (bw_tile_cols() as $col => $cdef) {
      $c = bw_tile_cell($d, $row, $col);
      if (!$c) { $o .= "<span class='bw2-cell'></span>"; continue; }
      $st = in_array($c['state'] ?? '', ['ok', 'attention', 'running'], true) ? $c['state'] : 'attention';
      $id = "$row.$col";
      $o .= "<span class='bw2-cell'><button type='button' class='bw2-dot is-$st' data-cell='" . bw_tile_h($id) . "' aria-expanded='false'"
          . " aria-controls='bw2-p-$row' aria-label='" . bw_tile_h("$title, {$cdef['aria']}, {$words[$st]}") . "'><i></i></button></span>";
      $panels .= bw_tile_panel($d, $row, $col, $c);
    }
    $o .= "</div><div class='bw2-prow' id='bw2-p-$row' hidden='hidden'>$panels</div>";
  }
  return $o . "</div>";
}
}
?>
