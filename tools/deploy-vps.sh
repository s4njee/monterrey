#!/usr/bin/env bash
# Runs the Monterrey server on a VPS over SSH, behind Caddy with an automatic
# HTTPS certificate. Settings are in vps.env (gitignored; see vps.env.example).
#
#   tools/deploy-vps.sh server        build here, ship the image, (re)start; creates the admin once
#   tools/deploy-vps.sh books DIR     copy a folder of EPUB/CBZ/PDF files into the server's library
#   tools/deploy-vps.sh reader NAME   create a reader account; its password is saved in vps.env
#   tools/deploy-vps.sh status        health, version and library counts
#   tools/deploy-vps.sh logs          follow the server log
#
# On the VPS everything lives in /srv/monterrey: books/ (the library, read-only to the
# server), data/ (database, covers, admin uploads), caddy/ (certificates).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f vps.env ]]; then
  echo "deploy-vps: no vps.env (copy vps.env.example)" >&2
  exit 2
fi
# shellcheck source=/dev/null
source vps.env
: "${VPS_HOST:?set VPS_HOST in vps.env}" "${VPS_DOMAIN:?set VPS_DOMAIN in vps.env}"
url=https://$VPS_DOMAIN
remote=/srv/monterrey
ssh_() { ssh -o BatchMode=yes -o ConnectTimeout=15 "$VPS_HOST" "$@"; }

# Saves KEY=VALUE in vps.env (replacing an earlier value).
remember() {
  local key=$1 value=$2
  grep -v "^$key=" vps.env >vps.env.tmp || true
  printf '%s=%q\n' "$key" "$value" >>vps.env.tmp
  mv vps.env.tmp vps.env
  chmod 600 vps.env
}

new_password() { python3 -c 'import secrets; print(secrets.token_urlsafe(15))'; }

# Signs in as the admin and prints a device token (revoked again by `signout`).
signin() {
  curl -fsS "$url/api/auth/login" -H 'Content-Type: application/json' \
    -d "$(python3 -c 'import json,sys; print(json.dumps({"username":sys.argv[1],"password":sys.argv[2],"client":"device","deviceName":"deploy-vps","platform":"linux"}))' "$VPS_ADMIN_USER" "$VPS_ADMIN_PASSWORD")" |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])'
}
signout() { curl -fsS -X POST "$url/api/auth/logout" -H "Authorization: Bearer $1" >/dev/null || true; }

case ${1:-} in
server)
  # The VPS builds the image from the last commit: the source (3 MB) is a quarter of
  # the image's size, and rsync resumes it if the connection drops.
  version=$(git rev-parse --short HEAD)
  archive=$(mktemp --suffix=.tar.gz)
  trap 'rm -f "$archive"' EXIT
  git archive --format=tar.gz -9 -o "$archive" HEAD server docker web .dockerignore
  ssh_ "mkdir -p $remote/build"
  echo "Sending the source ($version) to $VPS_HOST…"
  for try in 1 2 3 4 5 6 7 8 9 10; do
    rsync --partial --timeout=60 "$archive" "$VPS_HOST:$remote/build/src.tar.gz" && break
    [[ $try == 10 ]] && exit 1
    sleep 3
  done
  echo "Building on the VPS…"
  ssh_ "set -e; rm -rf $remote/build/src; mkdir $remote/build/src; tar -xzf $remote/build/src.tar.gz -C $remote/build/src;
    docker build -q -f $remote/build/src/docker/Dockerfile --build-arg VERSION=$version -t monterrey:vps $remote/build/src >/dev/null"
  ssh_ "DOMAIN=$VPS_DOMAIN REMOTE=$remote bash -s" <<'EOF'
set -euo pipefail
mkdir -p "$REMOTE/books" "$REMOTE/data/uploads" "$REMOTE/caddy"
# The server image runs as distroless's nonroot user.
chown -R 65532:65532 "$REMOTE/data"
cat >"$REMOTE/Caddyfile" <<CADDY
$DOMAIN {
	encode zstd gzip
	reverse_proxy 127.0.0.1:8080
}
CADDY
docker rm -f monterrey caddy >/dev/null 2>&1 || true
# More settings, such as MONTERREY_OIDC_*, one NAME=value a line.
extra=()
[[ -f $REMOTE/server.env ]] && extra=(--env-file "$REMOTE/server.env")
docker run -d --name monterrey --restart unless-stopped --network host --user 65532:65532 \
  -e MONTERREY_LISTEN=127.0.0.1:8080 \
  -e MONTERREY_PUBLIC_URL="https://$DOMAIN" \
  -e MONTERREY_NAME=Monterrey \
  -e MONTERREY_DISCOVERY=false \
  -e MONTERREY_TRUSTED_PROXIES=127.0.0.1,::1 \
  -e MONTERREY_LIBRARIES=Library=/books \
  -e MONTERREY_UPLOADS_DIR=/data/uploads \
  -v "$REMOTE/books:/books:ro" -v "$REMOTE/data:/data" "${extra[@]}" \
  monterrey:vps >/dev/null
docker run -d --name caddy --restart unless-stopped --network host \
  -v "$REMOTE/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$REMOTE/caddy:/data" \
  caddy:2 >/dev/null
docker image prune -f >/dev/null
# Keep a week of build cache: enough to make the next build quick, not enough to fill the disk.
docker builder prune -f --filter until=168h >/dev/null
EOF
  echo -n "Waiting for $url "
  for _ in $(seq 1 60); do
    if curl -fsS -o /dev/null "$url/healthz" 2>/dev/null; then break; fi
    echo -n .
    sleep 2
  done
  echo
  curl -fsS "$url/healthz" >/dev/null || {
    echo "deploy-vps: $url isn't answering; see: tools/deploy-vps.sh logs" >&2
    exit 1
  }
  # First start: create the admin account (never changes an existing one).
  if curl -fsS "$url/api/setup" | grep -q '"needsSetup":true'; then
    : "${VPS_ADMIN_USER:=admin}"
    VPS_ADMIN_PASSWORD=$(new_password)
    curl -fsS -o /dev/null "$url/api/setup" -H 'Content-Type: application/json' \
      -d "$(python3 -c 'import json,sys; print(json.dumps({"username":sys.argv[1],"password":sys.argv[2],"client":"web"}))' "$VPS_ADMIN_USER" "$VPS_ADMIN_PASSWORD")"
    remember VPS_ADMIN_USER "$VPS_ADMIN_USER"
    remember VPS_ADMIN_PASSWORD "$VPS_ADMIN_PASSWORD"
    echo "Created the admin account \"$VPS_ADMIN_USER\" (password in vps.env)."
  fi
  echo "Up: $url"
  ;;
books)
  dir=${2:?usage: deploy-vps.sh books DIR}
  rsync -rt --info=stats1 --include='*/' --include='*.epub' --include='*.cbz' --include='*.pdf' --exclude='*' \
    "${dir%/}/" "$VPS_HOST:$remote/books/"
  echo "Copied; the server picks new books up within seconds."
  ;;
reader)
  name=${2:?usage: deploy-vps.sh reader NAME}
  password=$(new_password)
  token=$(signin)
  trap 'signout "$token"' EXIT
  curl -fsS -o /dev/null "$url/api/admin/users" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
    -d "$(python3 -c 'import json,sys; print(json.dumps({"username":sys.argv[1],"password":sys.argv[2],"isAdmin":False}))' "$name" "$password")"
  key=VPS_READER_$(echo "$name" | tr -c 'A-Za-z0-9\n' _ | tr a-z A-Z)
  remember "$key" "$password"
  echo "Created \"$name\" on $url (password: $key in vps.env)."
  ;;
status)
  curl -fsS "$url/healthz" && echo
  token=$(signin)
  trap 'signout "$token"' EXIT
  curl -fsS "$url/api/admin/libraries" -H "Authorization: Bearer $token" |
    python3 -c 'import json,sys; d=json.load(sys.stdin); [print(l.get("name"), l.get("bookCount", l.get("books")), sep=": ") for l in (d if isinstance(d,list) else d.get("libraries",[]))]'
  ;;
logs) ssh_ 'docker logs -f --tail 50 monterrey' ;;
*)
  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
  ;;
esac
