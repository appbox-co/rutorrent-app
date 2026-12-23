#!/usr/bin/env bash
# Set RUTORRENT_USER's password in .htpasswd to RUTORRENT_PASSWORD, once for
# each password.
#
# start.sh used to write .htpasswd only when it was missing, so a password
# changed in Appbox never reached an installed instance. login-applied holds a
# hash of the last password this script set. While it matches, .htpasswd is
# left alone, so a password edited by hand survives a restart or an update.
# Other users' logins are always kept. That includes the old name's login when
# RUTORRENT_USER changes, which must be removed by hand.
#
# An instance from before login-applied existed gets the Appbox password on
# its first start. Its .htpasswd can't show whether that password is new:
# images before November 2025 wrote DES crypt hashes, which cover only the
# first eight characters.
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

# hash_password [openssl options]: the password's apr1 hash
hash_password() {
    printf '%s' "$RUTORRENT_PASSWORD" | openssl passwd -apr1 "$@" -stdin
}

if [[ -s "$login_file" && -s "$applied_file" ]]; then
    applied=$(cat "$applied_file")
    if [[ "$(hash_password -salt "$(cut -d'$' -f3 <<< "$applied")")" == "$applied" ]]; then
        exit 0
    fi
fi

umask 027
new_hash=$(hash_password)
{
    printf '%s:%s\n' "$RUTORRENT_USER" "$new_hash"
    [[ ! -f "$login_file" ]] || awk -F: '$1 != ENVIRON["RUTORRENT_USER"]' "$login_file"
} > "$login_file.new"
chown nginx:nginx "$login_file.new"
mv "$login_file.new" "$login_file"
printf '%s\n' "$new_hash" > "$applied_file"
echo "ruTorrent login: set from the Appbox password"
