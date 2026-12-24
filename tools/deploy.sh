#!/usr/bin/env bash
# Deploys Monterrey: the server in Docker on this machine, and the iOS app to a device
# connected to a Mac reachable over SSH. See deploy.md.
#
#   tools/deploy.sh server    # build and (re)start the server with Docker Compose
#   tools/deploy.sh ios       # copy the app to the Mac, build, install on the device
#   tools/deploy.sh all       # both
#   tools/deploy.sh ios-setup # once: let the Mac build without asking for a password
#   tools/deploy.sh devices   # list devices and signing teams on the Mac
#   tools/deploy.sh status    # server health, URL and last scan
#
# Settings: .env (server, see .env.example) and deploy.env (iOS, see deploy.env.example).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

say() { printf '\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

env_value() { # file, key → value (no shell evaluation of the file)
  sed -n "s/^$2=//p" "$1" 2>/dev/null | tail -1
}

load_deploy_env() {
  [[ -f deploy.env ]] || die "deploy.env is missing: cp deploy.env.example deploy.env and fill it in"
  MAC_HOST=$(env_value deploy.env MAC_HOST)
  MAC_DIR=$(env_value deploy.env MAC_DIR); MAC_DIR=${MAC_DIR:-Projects/monterrey}
  IOS_TEAM=$(env_value deploy.env IOS_TEAM)
  IOS_DEVICE=$(env_value deploy.env IOS_DEVICE)
  IOS_BUNDLE=$(env_value deploy.env IOS_BUNDLE); IOS_BUNDLE=${IOS_BUNDLE:-dev.monterrey.monterrey}
  [[ -n $MAC_HOST ]] || die "set MAC_HOST in deploy.env"
}

lan_ip() {
  ip route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}'
}

server_url() {
  local port; port=$(env_value .env MONTERREY_PORT)
  echo "http://$(lan_ip):${port:-8080}"
}

cmd_server() {
  [[ -f .env ]] || die ".env is missing: cp .env.example .env and set BOOKS_DIR"
  local books; books=$(env_value .env BOOKS_DIR)
  [[ -d $books ]] || die "BOOKS_DIR ($books) is not a folder on this machine"
  # Extra folders from compose.override.yaml: Docker would create a missing one, empty and root-owned.
  local extra
  while read -r extra; do
    [[ -d $extra ]] || die "compose.override.yaml mounts $extra, which is not a folder on this machine"
  done < <(sed -nE 's/^ *- *(\/[^:]+):\/.*/\1/p' compose.override.yaml 2>/dev/null)
  local data; data=$(env_value .env DATA_DIR); data=${data:-./data}
  mkdir -p "$data" # created here so it is owned by you, not root
  [[ ,$(env_value .env COMPOSE_PROFILES), == *,kavita,* ]] && mkdir -p "$data/kavita"

  say "Building and starting the server"
  docker compose up -d --build

  say "Waiting for the health check"
  local id status=""; id=$(docker compose ps -q monterrey)
  for _ in $(seq 1 60); do
    status=$(docker inspect -f '{{.State.Health.Status}}' "$id" 2>/dev/null || true)
    [[ $status == healthy ]] && break
    sleep 2
  done
  [[ $status == healthy ]] || { docker compose logs --tail 30 monterrey; die "server is not healthy ($status)"; }
  cmd_status
}

cmd_status() {
  local url; url=$(server_url)
  local id; id=$(docker compose ps -q monterrey 2>/dev/null || true)
  [[ -n $id ]] || die "the server is not running (tools/deploy.sh server)"
  echo "Server:   $url  ($(docker inspect -f '{{.State.Health.Status}}' "$id"))"
  if curl -fsS "$url/api/setup" 2>/dev/null | grep -q '"needsSetup":true'; then
    echo "Setup:    not done yet. Open $url in a browser and create the admin account."
  else
    echo "Setup:    done (sign in at $url)"
  fi
  # Latest scan per library: "<name>: <seen> books, <failed> unreadable".
  # (No scan has finished yet right after a restart; that's not an error.)
  { docker logs "$id" 2>&1 | grep '"msg":"scan finished"' || true; } |
    sed -E 's/.*"library":"([^"]*)".*"seen":([0-9]+).*"failed":([0-9]+).*/\1\t\2\t\3/' |
    awk -F'\t' '{ last[$1] = $0; if (!($1 in order)) { order[$1] = ++n; names[n] = $1 } }
      END { for (i = 1; i <= n; i++) { split(last[names[i]], f, "\t")
        printf "Library:  %s: %s books, %s unreadable\n", f[1], f[2], f[3] } }'
}

cmd_devices() {
  load_deploy_env
  ssh -o BatchMode=yes "$MAC_HOST" 'xcrun devicectl list devices 2>&1 | grep -E "^Name|physical"
    echo; echo "Signing teams in Xcode:"
    defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null |
      grep -E "teamID|teamName" | paste - - | sed -E "s/ *teamID = ([^;]*);.*teamName = \"?([^\";]*)\"?;/  \1  \2/"'
}

AGENT=dev.monterrey.deploy

# Queues a build for the agent in the Mac's desktop session and streams its log.
build_with_agent() {
  local id; id="$(date +%Y%m%d-%H%M%S)-$RANDOM"
  say "Building and installing on the Mac (build agent, no password)"
  ssh "$MAC_HOST" "mkdir -p ~/.monterrey-deploy/queue ~/.monterrey-deploy/logs &&
    printf 'TEAM=%s\nDEVICE=%s\nBUNDLE=%s\n' '$IOS_TEAM' '$IOS_DEVICE' '$IOS_BUNDLE' > ~/.monterrey-deploy/queue/.$id &&
    mv ~/.monterrey-deploy/queue/.$id ~/.monterrey-deploy/queue/$id"
  # Stream the log until the build writes its exit status.
  ssh "$MAC_HOST" "cd ~/.monterrey-deploy/logs
    for i in \$(seq 1 60); do [ -f $id.log ] && break; sleep 0.5; done
    if [ ! -f $id.log ]; then
      echo 'The build agent did not pick up the request. Is someone logged in to the Mac?' >&2
      echo '(tools/deploy.sh ios-setup reinstalls it; see deploy.md)' >&2
      exit 3
    fi
    tail -n +1 -f $id.log & tailer=\$!
    while [ ! -f $id.status ]; do sleep 1; done
    sleep 1; kill \$tailer 2>/dev/null
    exit \$(cat $id.status)"
}

# Installs the build agent: a LaunchAgent in the logged-in user's desktop session,
# where the login keychain is unlocked, so builds need no password.
cmd_ios_setup() {
  load_deploy_env
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$MAC_HOST" true ||
    die "cannot SSH to $MAC_HOST without a password (see deploy.md, 'SSH key')"
  ssh "$MAC_HOST" "mkdir -p '$MAC_DIR/tools'"
  rsync -az tools/ios-remote-install.sh tools/ios-build-agent.sh "$MAC_HOST:$MAC_DIR/tools/"
  say "Installing the build agent ($AGENT) on $MAC_HOST"
  ssh "$MAC_HOST" "set -e
    mkdir -p ~/Library/LaunchAgents ~/.monterrey-deploy/queue ~/.monterrey-deploy/logs
    chmod 700 ~/.monterrey-deploy
    cat > ~/Library/LaunchAgents/$AGENT.plist <<PLIST
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\"><dict>
  <key>Label</key><string>$AGENT</string>
  <key>ProgramArguments</key><array>
    <string>/bin/zsh</string><string>\$HOME/$MAC_DIR/tools/ios-build-agent.sh</string>
  </array>
  <key>QueueDirectories</key><array><string>\$HOME/.monterrey-deploy/queue</string></array>
  <key>StandardOutPath</key><string>\$HOME/.monterrey-deploy/agent.log</string>
  <key>StandardErrorPath</key><string>\$HOME/.monterrey-deploy/agent.log</string>
</dict></plist>
PLIST
    launchctl bootout gui/\$(id -u)/$AGENT 2>/dev/null || true
    launchctl bootstrap gui/\$(id -u) ~/Library/LaunchAgents/$AGENT.plist
    launchctl print gui/\$(id -u)/$AGENT | grep -E 'state|path' | head -3"
  say "Done. 'tools/deploy.sh ios' now builds without a password while you're logged in to the Mac."
}

cmd_ios() {
  load_deploy_env
  [[ -n $IOS_TEAM && -n $IOS_DEVICE ]] || die "set IOS_TEAM and IOS_DEVICE in deploy.env (tools/deploy.sh devices lists them)"
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$MAC_HOST" true ||
    die "cannot SSH to $MAC_HOST without a password (see deploy.md, 'SSH key')"

  say "Copying the app to $MAC_HOST:$MAC_DIR"
  ssh "$MAC_HOST" "mkdir -p '$MAC_DIR/tools'"
  rsync -az --delete \
    --exclude build/ --exclude .dart_tool/ --exclude ios/Pods/ --exclude ios/.symlinks/ \
    --exclude android/.gradle/ --exclude ios/Flutter/Generated.xcconfig \
    --exclude ios/Flutter/flutter_export_environment.sh \
    app design "$MAC_HOST:$MAC_DIR/"
  rsync -az tools/ios-remote-install.sh tools/ios-build-agent.sh "$MAC_HOST:$MAC_DIR/tools/"

  if ssh "$MAC_HOST" "test -f ~/Library/LaunchAgents/$AGENT.plist"; then
    build_with_agent
  else
    say "Building and installing on the Mac (it will ask for your Mac password to unlock the keychain)"
    echo "    (run 'tools/deploy.sh ios-setup' once to build without a password)"
    ssh -t "$MAC_HOST" "zsh '$MAC_DIR/tools/ios-remote-install.sh' '$IOS_TEAM' '$IOS_DEVICE' '$IOS_BUNDLE'"
  fi

  echo
  echo "In the app, pick the server under 'On this network' (or enter $(server_url | sed 's#^http://##')) and sign in."
}

case "${1:-}" in
  server) cmd_server ;;
  ios) cmd_ios ;;
  ios-setup) cmd_ios_setup ;;
  all) cmd_server; cmd_ios ;;
  devices) cmd_devices ;;
  status) cmd_status ;;
  *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
