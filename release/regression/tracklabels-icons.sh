#!/bin/sh
# tracklabels: tracker icon downloads must not take every PHP worker.
#
# On each page load the web UI requests
# plugins/tracklabels/action.php?tracker=<host> for every tracker's icon.
# action.php downloaded http://<host>/favicon.ico with HTTP_TIME_OUT (300 s)
# and remembered only successes, so a torrent with many dead trackers kept
# the image's three PHP workers busy and the rest of ruTorrent returned
# 502/504.
#
# A local test tracker on 127.0.0.1:80 answers requests for the host
# "localhost" with an icon and never answers any other host. The check runs
# action.php in php-fpm, the way nginx calls it:
#   1. a tracker that never answers: action.php must give up within 30 s,
#      save no icon and leave a .miss marker;
#   2. the same tracker again: it must answer at once without connecting;
#   3. a tracker that answers: its icon must be saved and sent, and sent
#      again from the cache without connecting;
#   4. a tracker value that points outside the trackers directory: the file
#      there must not be sent.
# Then, with the PHP CLI, it checks that while one request is downloading,
# a request for another host does not wait and does not write a marker.
# Last, it starts the image through start.sh on an instance whose web UI
# still has the old action.php, and checks start.sh replaced it.
set -eu
. /release/regression/lib/fpm.sh

check_dir=$(mktemp -d /tmp/tracklabels.XXXXXX)
user=regression
script=/sources/html/plugins/tracklabels/action.php
trackers=/torrents/config/rutorrent/users/$user/settings/trackers

# icon <query string>: request action.php through php-fpm; prints the body
icon() {
    timeout 60 php7.2 -n "$regression_lib/fcgi.php" 127.0.0.1 "$fpm_port" - \
        "SCRIPT_FILENAME=$script" "SCRIPT_NAME=/plugins/tracklabels/action.php" \
        "REQUEST_URI=/plugins/tracklabels/action.php?$1" "QUERY_STRING=$1" \
        "REQUEST_METHOD=GET" "DOCUMENT_ROOT=/sources/html" "REMOTE_USER=$user" \
        "SERVER_PROTOCOL=HTTP/1.1" "GATEWAY_INTERFACE=CGI/1.1" \
        "SERVER_NAME=localhost" "SERVER_PORT=80" "REMOTE_ADDR=127.0.0.1"
}

# cli_icon <host>: run action.php with the PHP CLI as nginx
cli_icon() {
    timeout 60 runuser -u nginx -- php7.2 -d display_errors=0 -r '
        $_SERVER["REMOTE_USER"] = $argv[1];
        $_REQUEST["tracker"] = $argv[2];
        include $argv[3];
    ' -- "$user" "$1" "$script" > /dev/null 2>&1
}

# connections <host>: how many requests the test tracker received for <host>
connections() {
    grep -c "^request $1\$" "$check_dir/requests" || true
}

mkdir -p /torrents/config/rutorrent
chown nginx:nginx /torrents/config/rutorrent
printf '127.0.0.1 slow-a.test slow-b.test\n' >> /etc/hosts
fpm_start 9731 display_errors=0 log_errors=1

: > "$check_dir/requests"
php7.2 -n -r '
    $server = stream_socket_server("tcp://127.0.0.1:80", $errno, $errstr);
    if (!$server) { fwrite(STDERR, "listen: $errstr\n"); exit(1); }
    file_put_contents($argv[1], "ready\n", FILE_APPEND);
    $held = array();
    while (true) {
        $client = @stream_socket_accept($server, 3600);
        if (!$client) continue;
        stream_set_timeout($client, 2);
        $head = "";
        while (($line = fgets($client)) !== false && rtrim($line) !== "")
            $head .= $line;
        $host = preg_match("/^Host: *([^\r\n:]+)/mi", $head, $m) ? $m[1] : "-";
        file_put_contents($argv[1], "request $host\n", FILE_APPEND);
        if ($host === "localhost") {
            fwrite($client, "HTTP/1.0 200 OK\r\nContent-Type: image/x-icon\r\nContent-Length: 18\r\n\r\nregression-icon-ok");
            fclose($client);
        } else {
            $held[] = $client;
        }
    }
' -- "$check_dir/requests" &
listener=$!
trap 'kill "$listener" 2>/dev/null || true; fpm_stop' EXIT
attempt=0
until grep -q ready "$check_dir/requests"; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 50 ] || fail "the test tracker did not start"
    sleep 0.1
done

echo "-- a tracker that never answers"
started=$(date +%s)
body=$(icon tracker=127.0.0.1) || fail "action.php did not finish within 60s for a tracker that never answers"
took=$(( $(date +%s) - started ))
[ "$(connections 127.0.0.1)" = 1 ] || fail "expected one request to the test tracker, saw $(connections 127.0.0.1)"
[ "$took" -le 30 ] || fail "action.php took ${took}s for a tracker that never answers"
[ -z "$body" ] || fail "action.php sent an icon for a tracker that never answered"
[ ! -e "$trackers/127.0.0.1.ico" ] || fail "an icon was saved for a tracker that never answered"
[ -f "$trackers/127.0.0.1.miss" ] || fail "no .miss marker after the failed download"
echo "  ok   gave up after ${took}s, no icon, marker written"

echo "-- the same tracker on the next page load"
started=$(date +%s)
body=$(icon tracker=127.0.0.1) || fail "action.php did not finish on the second request"
took=$(( $(date +%s) - started ))
[ "$(connections 127.0.0.1)" = 1 ] || fail "action.php asked the tracker again within the week"
[ "$took" -le 2 ] || fail "the second request took ${took}s"
echo "  ok   answered in ${took}s without asking the tracker"

echo "-- a tracker that answers"
body=$(icon tracker=localhost) || fail "action.php did not finish for a tracker that answers"
[ "$body" = regression-icon-ok ] || fail "the icon was not sent: $(printf '%s' "$body" | head -c 80)"
[ -f "$trackers/localhost.ico" ] || fail "the icon was not saved"
[ ! -e "$trackers/localhost.miss" ] || fail "a marker was written for a tracker that answered"
body=$(icon tracker=localhost) || fail "action.php did not finish for a cached icon"
[ "$body" = regression-icon-ok ] || fail "the cached icon was not sent"
[ "$(connections localhost)" = 1 ] || fail "the cached icon was downloaded again"
echo "  ok   icon saved, sent, and sent again from the cache"

echo "-- a tracker value outside the trackers directory"
printf 'regression-secret' > /tmp/regression-secret.png
body=$(icon tracker=..%2F..%2F..%2F..%2F..%2F..%2F..%2Ftmp%2Fregression-secret) \
    || fail "action.php did not finish for a path tracker value"
assert_not_contains "$body" regression-secret "path tracker value"
files_before=$(find "$trackers" -mindepth 1 | wc -l)
body=$(icon "tracker=127.0.0.2%0A") || fail "action.php did not finish for a name with a newline"
[ "$(find "$trackers" -mindepth 1 | wc -l)" = "$files_before" ] \
    || fail "a name with a trailing newline was accepted: $(ls -b "$trackers" | tr '\n' ' ')"
echo "  ok   file outside the trackers directory not sent, trailing newline refused"

echo "-- one download at a time"
cli_icon slow-a.test &
slow_a=$!
attempt=0
until [ "$(connections slow-a.test)" = 1 ]; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 100 ] || fail "the first download never reached the test tracker"
    sleep 0.1
done
started=$(date +%s)
cli_icon slow-b.test || fail "the second request failed"
took=$(( $(date +%s) - started ))
[ "$took" -le 2 ] || fail "a request waited ${took}s behind another host's download"
[ "$(connections slow-b.test)" = 0 ] || fail "two downloads ran at the same time"
[ ! -e "$trackers/slow-b.test.miss" ] || fail "a marker was written for a host that was not tried"
wait "$slow_a" || fail "the first download failed"
[ -f "$trackers/slow-a.test.miss" ] || fail "no marker after the first download"
echo "  ok   the second request answered in ${took}s without downloading"

kill "$listener" 2>/dev/null || true
fpm_stop

echo "-- start.sh replaces an instance's old action.php"
html=/torrents/config/rutorrent/html
mkdir -p "$html" /torrents/config/rtorrent
cp -a /sources/html/. "$html/"
printf '%s\n' '<?php /* regression: old action.php */' > "$html/plugins/tracklabels/action.php"
# An instance whose rc carries the 3.11-4 marker is not given a fresh copy of
# the web UI, which is the case on most starts.
printf '%s\n' '# Appbox ruTorrent 3.11-4 config' > /torrents/config/rtorrent/.rtorrent.rc
mkdir -p "$check_dir/bin"
cat > "$check_dir/bin/curl" <<'EOF'
#!/bin/sh
# Answers start.sh's install callback, which cannot reach the API offline.
echo 'HTTP/1.1 200 OK'
EOF
chmod 0755 "$check_dir/bin/curl"
env PATH="$check_dir/bin:$PATH" RUTORRENT_USER="$user" RUTORRENT_PASSWORD=regression \
    LISTENING_PORT=51413 DHT_PORT=51414 EXTERNAL_DOMAIN=http://127.0.0.1 INSTANCE_ID=0 \
    /scripts/start.sh >"$check_dir/start.log" 2>&1 &
attempt=0
until grep -q 'supervisord' "$check_dir/start.log" 2>/dev/null; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 300 ] || { tail -n 30 "$check_dir/start.log" >&2; fail "start.sh did not reach supervisord within 300s"; }
    sleep 1
done
cmp -s "$html/plugins/tracklabels/action.php" "$script" \
    || fail "start.sh left the old action.php in place"
[ "$(stat -c %U "$html/plugins/tracklabels/action.php")" = nginx ] \
    || fail "the new action.php is not owned by nginx"
echo "  ok   start.sh installed the image's action.php"

echo "PASS: tracklabels icons"
