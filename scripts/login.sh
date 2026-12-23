#!/usr/bin/env bash
# Set the ruTorrent login to RUTORRENT_USER and RUTORRENT_PASSWORD, once for
# each password.
#
# start.sh used to write .htpasswd only when it was missing, so a password
# changed in Appbox never reached an installed instance. login-applied is a
# copy of the last login set from the environment (user:hash):
#   - the environment does not match it: every login in .htpasswd is replaced,
#     and the old file is kept as htpasswd.previous;
#   - the environment matches it: .htpasswd is left alone, so logins added or
#     edited by hand survive a restart or an update.
# An instance from before login-applied existed is compared with its .htpasswd
# instead.
#
# This is a separate script because start.sh runs with "set -x", which would
# write the password to the container log.
#
# Usage: login.sh /torrents/config/rutorrent
set -euo pipefail

config=$1
login_file=$config/html/.htpasswd
applied_file=$config/login-applied

if [[ -z "${RUTORRENT_USER:-}" || -z "${RUTORRENT_PASSWORD:-}" ]]; then
    echo "ruTorrent login: no user or password was given, leaving the login as it is"
    exit 0
fi

# hash_password <openssl options>: the password's hash
hash_password() {
    printf '%s' "$RUTORRENT_PASSWORD" | openssl passwd "$@" -stdin 2> /dev/null
}

# saved_hash <file>: the hash the file holds for the user
saved_hash() {
    awk -F: '$1 == ENVIRON["RUTORRENT_USER"] { print $2; exit }' "$1"
}

# matches <hash>: whether it is a hash of the password. Images before
# November 2025 wrote DES crypt hashes, which start with a two-character salt.
matches() {
    case "$1" in
        '') return 1 ;;
        \$apr1\$*) [[ "$(hash_password -apr1 -salt "$(cut -d'$' -f3 <<< "$1")")" == "$1" ]] ;;
        *) [[ "$(hash_password -crypt -salt "${1:0:2}")" == "$1" ]] ;;
    esac
}

umask 027
if [[ -s "$login_file" ]]; then
    if [[ -s "$applied_file" ]]; then
        matches "$(saved_hash "$applied_file")" && exit 0
    elif matches "$(saved_hash "$login_file")"; then
        printf '%s:%s\n' "$RUTORRENT_USER" "$(saved_hash "$login_file")" > "$applied_file"
        exit 0
    fi
    cp "$login_file" "$config/htpasswd.previous"
fi

printf '%s:%s\n' "$RUTORRENT_USER" "$(hash_password -apr1)" > "$login_file.new"
chown nginx:nginx "$login_file.new"
mv "$login_file.new" "$login_file"
cp "$login_file" "$applied_file"
echo "ruTorrent login: set from the Appbox password"
