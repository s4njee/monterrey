#!/usr/bin/env bash
# Runs the Monterrey server on a Raspberry Pi (or any Linux box at home) over SSH, reachable
# from outside through a Cloudflare Tunnel. Settings are in pi.env (gitignored; see
# pi.env.example).
#
#   tools/deploy-pi.sh setup          install Docker on the Pi if it's missing (asks for sudo)
#   tools/deploy-pi.sh server         build on the Pi from the last commit and (re)start; creates the admin once
#   tools/deploy-pi.sh books DIR      copy a folder of EPUB/CBZ/PDF files into the Pi's first library
#   tools/deploy-pi.sh reader NAME    create a reader account; its password is saved in pi.env
#   tools/deploy-pi.sh status         health and library counts
#   tools/deploy-pi.sh logs           follow the server log
#   tools/deploy-pi.sh tunnel-logs    follow the Cloudflare Tunnel log
#
# On the Pi: PI_DIR (default ~/monterrey) holds data/ (database, covers, uploads) and the
# build. The book folders in PI_LIBRARIES stay where they are and are mounted read-only.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f pi.env ]]; then
  echo "deploy-pi: no pi.env (copy pi.env.example)" >&2
  exit 2
fi
# shellcheck source=/dev/null
source pi.env
: "${PI_HOST:?set PI_HOST in pi.env}" "${PI_LIBRARIES:?set PI_LIBRARIES in pi.env}"
: "${PI_DIR:=monterrey}" "${PI_PORT:=8080}" "${PI_TUNNEL_TOKEN:=}" "${PI_DOMAIN:=}"
ssh_() { ssh -o BatchMode=yes -o ConnectTimeout=15 "$PI_HOST" "$@"; }

# Without a tunnel (no PI_DOMAIN) the server is only reachable on the Pi itself, so
# account and status commands go through an SSH port forward.
if [[ -n $PI_DOMAIN ]]; then
  url=https://$PI_DOMAIN
else
  url=http://127.0.0.1:${PI_LOCAL_PORT:-18080}
fi
forward_pid=
forward() {
  [[ -n $PI_DOMAIN || -n $forward_pid ]] && return
  ssh -o BatchMode=yes -o ExitOnForwardFailure=yes -o LogLevel=ERROR -N -L "${url##*:}:127.0.0.1:$PI_PORT" "$PI_HOST" 2>/dev/null &
  forward_pid=$!
  for _ in $(seq 1 20); do curl -fsS -o /dev/null "$url/healthz" 2>/dev/null && return; sleep 0.5; done
  echo "deploy-pi: the server isn't answering on $PI_HOST; start it with: tools/deploy-pi.sh server" >&2
  exit 1
}
cleanup() { [[ -n $forward_pid ]] && kill "$forward_pid" 2>/dev/null || true; }
trap cleanup EXIT

# Saves KEY=VALUE in pi.env (replacing an earlier value).
remember() {
  local key=$1 value=$2
  grep -v "^$key=" pi.env >pi.env.tmp || true
  printf '%s=%q\n' "$key" "$value" >>pi.env.tmp
  mv pi.env.tmp pi.env
  chmod 600 pi.env
}

new_password() { python3 -c 'import secrets; print(secrets.token_urlsafe(15))'; }
json() { python3 -c 'import json,sys; it=iter(sys.argv[1:]); print(json.dumps({k: v for k, v in zip(it, it)}))' "$@"; }

# Signs in as the admin and prints a device token (revoked again by `signout`).
signin() {
  : "${PI_ADMIN_PASSWORD:?no admin password in pi.env yet; run: tools/deploy-pi.sh server}"
  curl -fsS "$url/api/auth/login" -H 'Content-Type: application/json' \
    -d "$(json username "$PI_ADMIN_USER" password "$PI_ADMIN_PASSWORD" client device deviceName deploy-pi platform linux)" |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])'
}
signout() { curl -fsS -X POST "$url/api/auth/logout" -H "Authorization: Bearer $1" >/dev/null || true; }

trim() { local v=$1; v=${v#"${v%%[![:space:]]*}"}; printf '%s' "${v%"${v##*[![:space:]]}"}"; }

# PI_LIBRARIES is "Name=/path/on/the/pi,Other=/path"; prints the first library's folder.
first_library() {
  local entry
  IFS=, read -ra entries <<<"$PI_LIBRARIES"
  for entry in "${entries[@]}"; do
    entry=$(trim "$entry")
    [[ -z $entry ]] && continue
    if [[ $entry != *=/* || ${entry%%=*} == "" ]]; then
      echo "deploy-pi: PI_LIBRARIES entry \"$entry\" must look like Name=/absolute/path" >&2
      exit 2
    fi
  done
  trim "$(cut -d, -f1 <<<"$PI_LIBRARIES")" | cut -d= -f2-
}

case ${1:-} in
setup)
  ssh -t "$PI_HOST" 'set -e
    if docker info >/dev/null 2>&1; then echo "Docker is ready."; exit 0; fi
    if ! command -v docker >/dev/null; then sudo apt-get update && sudo apt-get install -y docker.io; fi
    sudo usermod -aG docker "$USER"
    echo "Docker is installed. Sign out and back in (or reboot) so $USER can use it, then run: tools/deploy-pi.sh server"'
  ;;
server)
  ssh_ 'docker info >/dev/null 2>&1' || {
    echo "deploy-pi: Docker isn't usable on $PI_HOST; run: tools/deploy-pi.sh setup" >&2
    exit 1
  }
  first_library >/dev/null
  # The Pi builds the image from the last commit (the source is about 3 MB).
  version=$(git rev-parse --short HEAD)
  archive=$(mktemp --suffix=.tar.gz)
  trap 'rm -f "$archive"; cleanup' EXIT
  git archive --format=tar.gz -9 -o "$archive" HEAD server docker web .dockerignore
  ssh_ "mkdir -p $PI_DIR/build $PI_DIR/data/uploads"
  echo "Sending the source ($version) to $PI_HOST…"
  for try in 1 2 3 4 5; do
    rsync --partial --timeout=60 "$archive" "$PI_HOST:$PI_DIR/build/src.tar.gz" && break
    [[ $try == 5 ]] && exit 1
    sleep 3
  done
  echo "Building on the Pi (the first build takes several minutes)…"
  ssh_ "set -e; rm -rf $PI_DIR/build/src; mkdir $PI_DIR/build/src; tar -xzf $PI_DIR/build/src.tar.gz -C $PI_DIR/build/src
    docker build -q -f $PI_DIR/build/src/docker/Dockerfile --build-arg VERSION=$version -t monterrey:pi $PI_DIR/build/src >/dev/null
    # Keep a week of build cache: enough to make the next build quick, not enough to fill the disk.
    docker builder prune -f --filter until=168h >/dev/null; docker image prune -f >/dev/null"
  # The token goes to the Pi on stdin and into a file only its owner can read, never onto
  # a command line where other users could see it.
  printf 'TUNNEL_TOKEN=%s\n' "$PI_TUNNEL_TOKEN" |
    ssh_ "umask 077; cat >$PI_DIR/tunnel.env"
  # Settings go first on stdin, quoted for bash, so folder names with spaces or quotes survive.
  {
    printf 'DIR=%q PORT=%q PUBLIC_URL=%q HOST_LIBRARIES=%q\n' "$PI_DIR" "$PI_PORT" "${PI_DOMAIN:+https://$PI_DOMAIN}" "$PI_LIBRARIES"
    cat <<'EOF'
set -euo pipefail
cd ~ && DIR=$(realpath "$DIR")
trim() { local v=$1; v=${v#"${v%%[![:space:]]*}"}; printf '%s' "${v%"${v##*[![:space:]]}"}"; }
# Each book folder is mounted read-only at /libraries/<n>.
volumes=() libraries="" n=0
IFS=, read -ra entries <<<"$HOST_LIBRARIES"
for entry in "${entries[@]}"; do
  entry=$(trim "$entry")
  [[ -z $entry ]] && continue
  name=${entry%%=*} path=${entry#*=}
  if [[ ! -d $path ]]; then
    echo "deploy-pi: $path (library \"$name\") isn't a folder on the Pi" >&2
    exit 1
  fi
  n=$((n + 1))
  volumes+=(-v "$path:/libraries/$n:ro")
  libraries+="${libraries:+,}$name=/libraries/$n"
done
docker rm -f monterrey cloudflared >/dev/null 2>&1 || true
# Runs as the Pi user, so it can read the book folders and write data/ without chown.
# More settings, such as MONTERREY_OIDC_*, one NAME=value a line.
extra=()
[[ -f $DIR/server.env ]] && extra=(--env-file "$DIR/server.env")
docker run -d --name monterrey --restart unless-stopped --network host --user "$(id -u):$(id -g)" \
  -e MONTERREY_LISTEN=127.0.0.1:$PORT \
  -e MONTERREY_PUBLIC_URL="$PUBLIC_URL" \
  -e MONTERREY_NAME=Monterrey \
  -e MONTERREY_DISCOVERY=false \
  -e MONTERREY_TRUSTED_PROXIES=127.0.0.1,::1 \
  -e MONTERREY_LIBRARIES="$libraries" \
  -e MONTERREY_UPLOADS_DIR=/data/uploads \
  -v "$DIR/data:/data" "${volumes[@]}" "${extra[@]}" \
  monterrey:pi >/dev/null
if grep -q '^TUNNEL_TOKEN=.' "$DIR/tunnel.env"; then
  docker run -d --name cloudflared --restart unless-stopped --network host --env-file "$DIR/tunnel.env" \
    cloudflare/cloudflared:latest tunnel --no-autoupdate run >/dev/null
fi
for _ in $(seq 1 60); do
  [[ $(docker inspect -f '{{.State.Health.Status}}' monterrey) == healthy ]] && exit 0
  sleep 1
done
echo "deploy-pi: the server didn't become healthy; see: tools/deploy-pi.sh logs" >&2
exit 1
EOF
  } | ssh_ bash -s
  if [[ -n $PI_DOMAIN ]]; then
    echo -n "Waiting for $url "
    for _ in $(seq 1 30); do
      curl -fsS -o /dev/null "$url/healthz" 2>/dev/null && break
      echo -n .
      sleep 2
    done
    echo
    curl -fsS -o /dev/null "$url/healthz" || {
      echo "deploy-pi: the server is running on the Pi, but $url isn't reaching it." >&2
      echo "Check the tunnel's public hostname points at http://localhost:$PI_PORT; see: tools/deploy-pi.sh tunnel-logs" >&2
      exit 1
    }
  else
    forward
  fi
  # First start: create the admin account (never changes an existing one).
  if curl -fsS "$url/api/setup" | grep -q '"needsSetup":true'; then
    : "${PI_ADMIN_USER:=admin}"
    PI_ADMIN_PASSWORD=$(new_password)
    curl -fsS -o /dev/null "$url/api/setup" -H 'Content-Type: application/json' \
      -d "$(json username "$PI_ADMIN_USER" password "$PI_ADMIN_PASSWORD" client web)"
    remember PI_ADMIN_USER "$PI_ADMIN_USER"
    remember PI_ADMIN_PASSWORD "$PI_ADMIN_PASSWORD"
    echo "Created the admin account \"$PI_ADMIN_USER\" (password in pi.env)."
  fi
  if [[ -n $PI_DOMAIN ]]; then
    echo "Up: $url"
  else
    echo "Up on the Pi at 127.0.0.1:$PI_PORT (no PI_DOMAIN, so not reachable from outside yet)."
  fi
  ;;
books)
  dir=${2:?usage: deploy-pi.sh books DIR}
  rsync -rt --protect-args --info=stats1 --include='*/' --include='*.epub' --include='*.cbz' --include='*.pdf' --exclude='*' \
    "${dir%/}/" "$PI_HOST:$(first_library)/"
  echo "Copied; the server picks new books up within seconds."
  ;;
reader)
  name=${2:?usage: deploy-pi.sh reader NAME}
  forward
  password=$(new_password)
  token=$(signin)
  trap 'signout "$token"; cleanup' EXIT
  if ! reply=$(curl -sS --fail-with-body "$url/api/admin/users" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
    -d "$(json username "$name" password "$password")"); then
    echo "deploy-pi: couldn't create \"$name\": $(python3 -c 'import json,sys; print(json.load(sys.stdin).get("error",""))' <<<"$reply" 2>/dev/null || echo "$reply")" >&2
    exit 1
  fi
  key=PI_READER_$(echo "$name" | tr -c 'A-Za-z0-9\n' _ | tr a-z A-Z)
  remember "$key" "$password"
  echo "Created \"$name\" on $url (password: $key in pi.env)."
  ;;
status)
  forward
  curl -fsS "$url/healthz" && echo
  token=$(signin)
  trap 'signout "$token"; cleanup' EXIT
  curl -fsS "$url/api/admin/libraries" -H "Authorization: Bearer $token" |
    python3 -c 'import json,sys; d=json.load(sys.stdin); [print(l.get("name"), l.get("bookCount", l.get("books")), sep=": ") for l in (d if isinstance(d,list) else d.get("libraries",[]))]'
  ;;
logs) ssh_ 'docker logs -f --tail 50 monterrey' ;;
tunnel-logs) ssh_ 'docker logs -f --tail 50 cloudflared' ;;
*)
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
  ;;
esac
