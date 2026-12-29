#!/bin/bash
# Upgrade test: a Debian 13 system with the Gooseberry desktop from the
# published apt repository (the release users have today) is upgraded to
# the packages of a new repository, as the update notification would do,
# then rebooted and logged into.
#
#   ./upgrade-test.sh NEW_REPO_URL
#
#   NEW_REPO_URL   the repository to upgrade to, as the VM sees it; for a
#                  repository built on this computer, serve the website
#                  folder (python3 -m http.server 8765 --bind 127.0.0.1) and
#                  give http://10.0.2.2:8765/apt
#   OLD_REPO=URL   the repository installed first
#                  (default https://gooseberryos.github.io/apt)
#
# The new repository is signed with the same key, so only the URL of the
# source changes. Results: $WORK/upgrade-results-DATE (report.txt,
# screenshots, apt log).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
NEW_REPO="${1:?usage: upgrade-test.sh NEW_REPO_URL}"
OLD_REPO="${OLD_REPO:-https://gooseberryos.github.io/apt}"
OUT="$WORK/upgrade-results-$(date +%Y%m%d-%H%M%S)"
ENVF="$WORK/upgrade.env"
mkdir -p "$OUT"
REPORT="$OUT/report.txt"
PASSED=0 FAILED=0
log() { echo "[$(date +%T)] $*"; }
pass() { echo "PASS  $1" | tee -a "$REPORT"; PASSED=$((PASSED+1)); }
fail() { echo "FAIL  $1${2:+ ($2)}" | tee -a "$REPORT"; FAILED=$((FAILED+1)); }
check() { local n="$1"; shift; if "$@" >>"$OUT/run.log" 2>&1; then pass "$n"; else fail "$n"; fi; }
wait_for() { local t=$1; shift; local end=$((SECONDS+t)); until "$@" >/dev/null 2>&1; do
  [ $SECONDS -ge $end ] && return 1; sleep 2; done; }
echo "Upgrade test: $OLD_REPO -> $NEW_REPO ($(date -R))" > "$REPORT"

log "Installing the desktop from $OLD_REPO (about 10 minutes)"
TRY_ENV="$ENVF" MANUAL=1 APT_REPO="$OLD_REPO" "$HERE/run.sh" --desktop >"$OUT/install.out" 2>&1 \
  || { fail "install from $OLD_REPO" "see install.out"; exit 1; }
# shellcheck disable=SC1090
. "$ENVF"
trap 'python3 "$HERE/qmp.py" "$TRY_QMP" quit >/dev/null 2>&1; sleep 2; rm -rf "$TRY_RUN" "$ENVF"' EXIT
vssh() {
  ssh -i "$TRY_KEY" -p "$TRY_SSH_PORT" -o StrictHostKeyChecking=no -o ConnectTimeout=5 \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$TRY_USER@127.0.0.1" "$@"
}
vsudo() { vssh "echo $TRY_PASS | sudo -S -p '' sh -c $(printf '%q' "$*")"; }
qmp() { python3 "$HERE/qmp.py" "$TRY_QMP" "$@"; }
shot() { qmp screendump "$OUT/$1.png" && log "screenshot $1.png"; }
versions() { vssh "dpkg-query -W -f '\${Package} \${Version}\n' cocon 'gooseberry-*' openbox 2>/dev/null"; }

pass "desktop installed from $OLD_REPO"
versions | tee "$OUT/before.txt" | sed 's/^/  before: /' >> "$REPORT"

log "Switching the source to $NEW_REPO"
vsudo "sed -i 's#^URIs: .*#URIs: $NEW_REPO#' /etc/apt/sources.list.d/gooseberry.sources"
check "apt update with the new repository (signature accepted)" \
  vsudo "apt-get update 2>&1 | tee /tmp/upd.log; ! grep -qE '^(W|E):' /tmp/upd.log"
# what Software Update does with everything ticked: no questions
log "Upgrading (apt-get full-upgrade)"
vsudo "DEBIAN_FRONTEND=noninteractive apt-get -y full-upgrade" >"$OUT/apt.log" 2>&1; APT_RC=$?
# a release can be cocon alone or the gooseberry packages alone
check "full-upgrade succeeded" \
  bash -c "[ $APT_RC = 0 ] && grep -qE '^Setting up (cocon|gooseberry-desktop) \(' '$OUT/apt.log'"
check "no configuration file question" bash -c "! grep -q 'Configuration file' '$OUT/apt.log'"
versions | tee "$OUT/after.txt" | sed 's/^/  after: /' >> "$REPORT"
NEWV=$(vssh "apt-cache policy gooseberry-desktop | sed -n 's/ *Candidate: //p'")
check "gooseberry-desktop is the new repository's version ($NEWV)" \
  bash -c "grep -qx 'gooseberry-desktop $NEWV' '$OUT/after.txt'"
check "new packages pulled in (gooseberry-base, gooseberry-archive-keyring)" \
  bash -c "grep -q '^gooseberry-base ' '$OUT/after.txt' && grep -q '^gooseberry-archive-keyring ' '$OUT/after.txt'"
OBV=$(vssh "apt-cache policy openbox | sed -n 's/ *Candidate: //p'")
check "Openbox is Gooseberry's, from the new repository ($OBV)" \
  bash -c "[[ '$OBV' == *+gooseberry* ]] && grep -qxF 'openbox $OBV' '$OUT/after.txt'"
check "dpkg has nothing half-installed" vsudo "[ -z \"\$(dpkg --audit)\" ]"
check "nothing left to upgrade" \
  vssh "[ \"\$(LC_ALL=C apt-get -s -o Debug::NoLocking=1 --with-new-pkgs upgrade 2>/dev/null | grep -c '^Inst ')\" = 0 ]"
check "a source that points elsewhere is kept (the mirror)" \
  vssh "grep -qF 'URIs: $NEW_REPO' /etc/apt/sources.list.d/gooseberry.sources"
check "the system is named Gooseberry OS" vssh ". /etc/os-release; [ \"\$ID\" = gooseberry ] && [ \"\$ID_LIKE\" = debian ]"

log "Rebooting"
vsudo "systemctl reboot" >/dev/null 2>&1
sleep 20
if wait_for 240 vssh true; then pass "the upgraded system boots"; else fail "the upgraded system boots"; exit 1; fi
vssh "cat /proc/cmdline /proc/sys/kernel/printk" > "$OUT/cmdline.txt"
check "kernel errors stay off the console (loglevel=3 after quiet)" \
  bash -c "grep -q 'quiet.* loglevel=3' '$OUT/cmdline.txt' && tail -1 '$OUT/cmdline.txt' | grep -q '^3[[:space:]]'"
sleep 15
shot 01-greeter
qmp type "$TRY_PASS\\n"
get_session() { vssh "loginctl list-sessions --no-legend" | awk -v u="$TRY_USER" '$3==u && $4=="seat0" {f=1} END {exit !f}'; }
if wait_for 60 get_session; then pass "login after the upgrade"; else fail "login after the upgrade"; fi
sleep 10
shot 02-desktop
check "cocon-polkit is the polkit agent of the session" vssh "pgrep -u $TRY_USER -x cocon-polkit"
check "lxpolkit does not start next to it" vssh "! pgrep -u $TRY_USER -x lxpolkit"
check "Openbox runs" vssh "pgrep -u $TRY_USER -x openbox"
check "the panel and the dock run" vssh "pgrep -u $TRY_USER -x cocon-panel && pgrep -u $TRY_USER -x cocon-dock"

echo "Result: $PASSED passed, $FAILED failed" | tee -a "$REPORT"
log "Results: $OUT"
[ "$FAILED" = 0 ]
