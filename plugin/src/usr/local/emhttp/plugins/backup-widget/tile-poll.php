<?PHP
/* Poll endpoint for the dashboard tile (tile.js, every 15 s). Same renderer as
   the first paint, so the two cannot drift. Served under /plugins/, behind
   emhttp auth; reads two small cached files and never shells out. */
require_once '/usr/local/emhttp/plugins/backup-widget/tile.php';
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
echo bw_tile_body();
?>
