#!/bin/sh
# Login: a password changed in Appbox must replace the old one.
#
# start.sh wrote .htpasswd only when it was missing, so an update carried the
# new RUTORRENT_PASSWORD into the container but the old login kept working.
#
# The check starts the image through start.sh on an instance from before the
# change. Its .htpasswd has a second user, and a DES crypt hash of the old
# password, as images before November 2025 wrote it. DES crypt covers only the
# first eight characters, and the new password starts with the same eight.
# Through nginx:
#   1. the new password and the second user must work, and the old password
#      and its first eight characters must be refused;
#   2. the password must not be in start.sh's output, which is the container
#      log.
# Then it runs login.sh on its own:
#   3. with the same password, a password edited by hand must stay;
#   4. with another password, the edited one must be replaced and the second
#      user kept;
#   5. with an empty password, nothing must change.
set -eu

check_dir=$(mktemp -d /tmp/login.XXXXXX)
config=/torrents/config/rutorrent
login_file=$config/html/.htpasswd
user=regression

fail() {
    echo "FAIL: $*" >&2
    [ ! -f "$check_dir/start.log" ] || tail -n 30 "$check_dir/start.log" >&2
    exit 1
}

random_password() {
    head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-20
}

# login <user> <password>: the HTTP status nginx gives for the main page
login() {
    printf 'user = "%s:%s"\n' "$1" "$2" \
        | /usr/bin/curl -s -K - -o /dev/null -w '%{http_code}' --max-time 10 http://127.0.0.1/ || true
}

first_eight=$(random_password | cut -c1-8)
old=$first_eight$(random_password)
new=$first_eight$(random_password)
extra=$(random_password)

echo "-- an instance with an old login"
mkdir -p "$config/html" /torrents/config/rtorrent
cp -a /sources/html/. "$config/html/"
printf '%s\n' '# Appbox ruTorrent 3.11-4 config' > /torrents/config/rtorrent/.rtorrent.rc
{
    printf '%s:%s\n' "$user" "$(printf '%s' "$old" | openssl passwd -crypt -stdin 2>/dev/null)"
    printf 'extra:%s\n' "$(printf '%s' "$extra" | openssl passwd -apr1 -stdin)"
} > "$login_file"
mkdir -p "$check_dir/bin"
cat > "$check_dir/bin/curl" <<'STUB'
#!/bin/sh
# Answers start.sh's install callback, which cannot reach the API offline.
echo 'HTTP/1.1 200 OK'
STUB
chmod 0755 "$check_dir/bin/curl"
env PATH="$check_dir/bin:$PATH" RUTORRENT_USER="$user" RUTORRENT_PASSWORD="$new" \
    LISTENING_PORT=51413 DHT_PORT=51414 EXTERNAL_DOMAIN=http://127.0.0.1 INSTANCE_ID=0 \
    /scripts/start.sh >"$check_dir/start.log" 2>&1 &
start_pid=$!
attempt=0
until [ "$(login nobody wrong)" = 401 ]; do
    attempt=$((attempt + 1))
    kill -0 "$start_pid" 2>/dev/null || fail "start.sh exited before nginx answered"
    [ "$attempt" -lt 60 ] || fail "nginx did not answer with 401 within 60s"
    sleep 1
done
[ "$(login "$user" "$new")" = 200 ] || fail "the new password was refused"
[ "$(login "$user" "$old")" = 401 ] || fail "the old password still works"
[ "$(login "$user" "$first_eight")" = 401 ] || fail "the first eight characters are enough to log in"
[ "$(login extra "$extra")" = 200 ] || fail "the second user was removed"
[ "$(stat -c '%U %a' "$login_file")" = "nginx 640" ] || fail ".htpasswd is $(stat -c '%U %a' "$login_file")"
echo "  ok   the new password works, the old one is refused, the second user stays"
if grep -qF -- "$new" "$check_dir/start.log"; then
    fail "start.sh wrote the password to the container log"
fi
echo "  ok   the password is not in the container log"

# apply <password>: run login.sh the way start.sh does
apply() {
    RUTORRENT_USER=$user RUTORRENT_PASSWORD=$1 /scripts/login.sh "$config" > /dev/null
}

echo "-- the same password again"
edited=$(random_password)
{
    printf 'extra:%s\n' "$(printf '%s' "$extra" | openssl passwd -apr1 -stdin)"
    printf '%s:%s\n' "$user" "$(printf '%s' "$edited" | openssl passwd -apr1 -stdin)"
} > "$login_file"
apply "$new"
[ "$(login "$user" "$edited")" = 200 ] || fail "a password edited by hand was overwritten"
echo "  ok   a password edited by hand stays"

echo "-- another password"
next=$(random_password)
apply "$next"
[ "$(login "$user" "$next")" = 200 ] || fail "the next password was refused"
[ "$(login "$user" "$edited")" = 401 ] || fail "the edited password still works after a password change"
[ "$(login extra "$extra")" = 200 ] || fail "the second user was removed"
echo "  ok   replaced, the second user stays"

echo "-- an empty password"
cp "$login_file" "$check_dir/before"
apply ""
cmp -s "$login_file" "$check_dir/before" || fail "an empty password changed the login"
echo "  ok   nothing changed"

echo "PASS: login password"
