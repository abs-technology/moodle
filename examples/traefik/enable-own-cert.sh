#!/usr/bin/env bash
# Put an already-running IP-direct Moodle behind Traefik with a certificate
# you already have. Does not reinstall Moodle. Keeps the running image and
# MariaDB volume. change-domain.sh does the wwwroot / database rewrite.
#
# On the VM, after the PEM pair is in /tmp:
#
#   sudo ./enable-own-cert.sh --domain h63spy.com
#   sudo ./enable-own-cert.sh --domain h63spy.com \
#        --cert /tmp/fullchain.pem --key /tmp/privkey.pem
#
# Run from /opt/moodle, or from this examples/traefik directory. The script
# copies change-domain.sh onto the compose directory before calling it.
set -euo pipefail

RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; NC=$'\033[0m'
info() { printf '%s==>%s %s\n' "$GREEN" "$NC" "$*"; }
die()  { printf '%s[x]%s %s\n' "$RED" "$NC" "$*" >&2; exit 1; }

domain=""
cert_src=""
key_src=""
compose_dir=""
force=no

while [[ $# -gt 0 ]]; do
    case "$1" in
        --domain) domain="${2:?}"; shift 2 ;;
        --cert)   cert_src="${2:?}"; shift 2 ;;
        --key)    key_src="${2:?}"; shift 2 ;;
        --dir)    compose_dir="${2:?}"; shift 2 ;;
        --force)  force=yes; shift ;;
        -h|--help) sed -n '2,16p' "$0" | sed 's/^# \?//'; exit 0 ;;
        *) die "Unknown argument: $1" ;;
    esac
done

[[ $EUID -eq 0 ]] || die "Run with sudo."
[[ -n "$domain" ]] || die "--domain is required (e.g. h63spy.com)."

here="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

if [[ -z "$compose_dir" ]]; then
    if [[ -f "$here/docker-compose.yml" && -f "$here/.env" ]]; then
        compose_dir="$here"
    elif [[ -f /opt/moodle/docker-compose.yml && -f /opt/moodle/.env ]]; then
        compose_dir=/opt/moodle
    else
        die "No compose stack in $here or /opt/moodle. Pass --dir."
    fi
fi

[[ -f "$compose_dir/docker-compose.yml" && -f "$compose_dir/.env" ]] ||
    die "$compose_dir is not a Moodle compose directory."

find_pair() {
    local base="$1" c k
    for c in \
        "$base/fullchain.pem" \
        "$base/cert.pem" \
        "$base/${domain}.crt" \
        "$base/${domain}.pem"
    do
        k="${c%.crt}.key"
        k="${k%.pem}.key"
        case "$c" in
            */fullchain.pem) k="${c%fullchain.pem}privkey.pem" ;;
            */cert.pem)      k="${c%cert.pem}key.pem" ;;
        esac
        if [[ -r "$c" && -r "$k" ]]; then
            cert_src="$c"
            key_src="$k"
            return 0
        fi
    done
    return 1
}

if [[ -z "$cert_src$key_src" ]]; then
    find_pair /tmp || find_pair /tmp/ssl || true
fi
[[ -n "$cert_src" && -n "$key_src" ]] ||
    die "Put the full chain and key in /tmp (fullchain.pem + privkey.pem) or pass --cert and --key."
[[ -r "$cert_src" && -r "$key_src" ]] || die "Cannot read $cert_src or $key_src."

info "Stack: $compose_dir"
info "Domain: $domain"
info "Cert: $cert_src"
info "Key: $key_src"

# Always refresh the Traefik helper files from this checkout. Keep the
# running Moodle and MariaDB image tags so we do not roll the site.
src_compose="$here/docker-compose.yml"
[[ -f "$src_compose" ]] || src_compose="$compose_dir/docker-compose.traefik.yml"
[[ -f "$src_compose" ]] || die "No Traefik compose template next to this script."

install -d -m 0755 "$compose_dir/dynamic" "$compose_dir/certs"
install -m 0755 "$here/change-domain.sh" "$compose_dir/change-domain.sh"
if [[ -f "$here/dynamic/tls.yml.example" ]]; then
    install -m 0644 "$here/dynamic/tls.yml.example" "$compose_dir/dynamic/tls.yml.example"
fi

moodle_image="$(
    docker inspect abs-moodle --format '{{.Config.Image}}' 2>/dev/null || true
)"
[[ -n "$moodle_image" ]] ||
    moodle_image="$(sed -n 's/^[[:space:]]*image:[[:space:]]*//p' "$compose_dir/docker-compose.yml" | grep moodle-standard | head -1)"
[[ -n "$moodle_image" ]] || die "Cannot detect the running Moodle image."

mariadb_image="$(
    docker inspect abs-mariadb --format '{{.Config.Image}}' 2>/dev/null || true
)"
[[ -n "$mariadb_image" ]] || mariadb_image=mariadb:11.8.10

probe=/readyz
if docker exec abs-moodle test -e /var/www/health/readyz.php 2>/dev/null ||
   docker exec abs-moodle curl -fsS -o /dev/null http://localhost:8080/readyz 2>/dev/null; then
    probe=/readyz
elif docker exec abs-moodle curl -fsS -o /dev/null http://localhost:8080/healthz 2>/dev/null; then
    probe=/healthz
fi

tmp="$(mktemp)"
cp "$src_compose" "$tmp"
# Only rewrite image lines for the two app services.
awk -v moodle="$moodle_image" -v mdb="$mariadb_image" '
  $0 ~ /^[[:space:]]*image:[[:space:]]*abstechnology\/moodle-standard:/ { sub(/image:.*/, "image: " moodle); }
  $0 ~ /^[[:space:]]*image:[[:space:]]*mariadb:/ { sub(/image:.*/, "image: " mdb); }
  { print }
' "$tmp" >"$compose_dir/docker-compose.traefik.yml"
rm -f "$tmp"
sed -i "s|healthcheck.path=/readyz|healthcheck.path=${probe}|" \
    "$compose_dir/docker-compose.traefik.yml"

info "Traefik compose will keep Moodle $moodle_image and MariaDB $mariadb_image"
info "Traefik health check: $probe"

force_flag=()
[[ "$force" == yes ]] && force_flag=(--force)

cd "$compose_dir"
exec ./change-domain.sh --domain "$domain" --cert "$cert_src" --key "$key_src" \
    "${force_flag[@]}"
