#!/bin/sh
# Login: a password changed in Appbox must replace the old one.
#
# start.sh wrote .htpasswd only when it was missing, so an update carried the
# new RUTORRENT_PASSWORD into the container but the old login kept working.
#
# The check starts the image through start.sh on an instance whose .htpasswd
# is from before the change: a DES crypt hash of the old password, as images
# before November 2025 wrote it, and a second login. Through nginx:
#   1. the new password must work, and the old password, its first eight
#      characters and the second login must be refused;
#   2. the password must not be in start.sh's output, which is the container
#      log.
# Then it runs login.sh on its own:
#   3. with the same password, a login edited by hand must stay;
#   4. with another password, the edited login must be replaced and the old
#      file kept;
#   5. with another user name, the login must follow it;
#   6. with an empty password, nothing must change;
#   7. on an instance from before login-applied existed whose .htpasswd
#      already has the password, in either hash format, a second login must
#      stay, and the next password change must still be applied.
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

old=$(random_password)
new=$(random_password)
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
[ "$(login "$user" "$(printf '%s' "$old" | cut -c1-8)")" = 401 ] || fail "the old password's first eight characters still work"
[ "$(login extra "$extra")" = 401 ] || fail "the second login still works"
[ "$(stat -c '%U %a' "$login_file")" = "nginx 640" ] || fail ".htpasswd is $(stat -c '%U %a' "$login_file")"
echo "  ok   the new password works, every old login is refused"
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
printf '%s:%s\n' "$user" "$(printf '%s' "$edited" | openssl passwd -apr1 -stdin)" > "$login_file"
apply "$new"
[ "$(login "$user" "$edited")" = 200 ] || fail "a login edited by hand was overwritten"
echo "  ok   a login edited by hand stays"

echo "-- another password"
cp "$login_file" "$check_dir/before"
next=$(random_password)
apply "$next"
[ "$(login "$user" "$next")" = 200 ] || fail "the next password was refused"
[ "$(login "$user" "$edited")" = 401 ] || fail "the edited login still works after a password change"
cmp -s "$config/htpasswd.previous" "$check_dir/before" || fail "the old login file was not kept"
echo "  ok   replaced, old file kept"

echo "-- another user name"
user=renamed
apply "$next"
[ "$(login "$user" "$next")" = 200 ] || fail "the new user name was refused"
[ "$(login regression "$next")" = 401 ] || fail "the old user name still works"
echo "  ok   the login follows the user name"

echo "-- an empty password"
cp "$login_file" "$check_dir/before"
apply ""
cmp -s "$login_file" "$check_dir/before" || fail "an empty password changed the login"
echo "  ok   nothing changed"

for format in crypt apr1; do
    echo "-- an instance from before login-applied, $format, password unchanged"
    rm -f "$config/login-applied"
    current=$(random_password)
    {
        printf 'extra:%s\n' "$(printf '%s' "$extra" | openssl passwd -apr1 -stdin)"
        printf '%s:%s\n' "$user" "$(printf '%s' "$current" | openssl passwd "-$format" -stdin 2>/dev/null)"
    } > "$login_file"
    cp "$login_file" "$check_dir/before"
    apply "$current"
    cmp -s "$login_file" "$check_dir/before" || fail "the login changed although the password did not"
    next=$(random_password)
    apply "$next"
    [ "$(login "$user" "$next")" = 200 ] || fail "the next password was refused"
    [ "$(login "$user" "$current")" = 401 ] || fail "the old password still works after a password change"
    echo "  ok   left alone, then replaced when the password changed"
done

echo "PASS: login password"
