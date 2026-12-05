#!/bin/bash
# Installs tldraw-mcp (MCP server for tldraw office and Claude Desktop) on macOS.
#   curl -fsSL https://wpp-jamie-mills.github.io/tldraw-mcp-site/install.sh | bash
# Check an install, or see the next step:   ... | bash -s -- --status
# For an agent or a script: --no-input asks nothing and changes nothing unless --yes is given; --dry-run downloads and
# checks the release, prints what would change and exits 0 without changing anything:
#   curl -fsSL <same url> | bash -s -- --dry-run --no-input
#   curl -fsSL <same url> | bash -s -- --no-input --yes [--install-bun]
#
# What it does, in this order (every question comes before any change):
#   1 checks the Mac, the tools, tldraw office and Claude Desktop; 2 checks folders and versions; 3 finds Bun;
#   4 reads Claude Desktop's config and checks for data folder conflicts; 5 asks any questions; 6 downloads and
#   checks the release; 7 installs Bun if allowed; 8 installs the release and ensures the data folder;
#   9 adds or updates the "tldraw-office" entry in Claude Desktop's config; 10 opens Claude Desktop if it isn't
#   running (never quits it); 11 prints the next steps.
#
# Integrity: the release's SHA-256 comes from the same site as the release. It catches a damaged or half-served
# download. It does not protect against a compromised site.
#
# Environment & test overrides (test overrides print "test override in use: NAME"):
#   TLDRAW_HOME                 Install folder (--dir wins; default ~/.tldraw-mcp)
#   TLDRAW_MCP_DATA_DIR         Data folder for settings/tokens/updates (--data-dir wins;
#                               default ~/Library/Application Support/tldraw-mcp)
#   TLDRAW_INSTALL_BASE         Download base URL (https, or loopback http://127.0.0.1 / http://localhost / file://)
#   TLDRAW_INSTALL_TTY          Where questions are read from (default /dev/tty; /dev/null = no terminal)
#   TLDRAW_INSTALL_NO_OPEN      1 = don't open Claude Desktop
#   TLDRAW_INSTALL_CLAUDE_APP   Path to Claude.app (default /Applications/Claude.app)
#   TLDRAW_CLAUDE_CONFIG        Path to claude_desktop_config.json
#   TLDRAW_CLAUDE_LOGS          Path to Claude logs folder (default ~/Library/Logs/Claude)
#   TLDRAW_TLDRAW_APP           Path to tldraw office.app (default /Applications/tldraw office.app)
#   TLDRAW_BREW                 Path to Homebrew's brew, or "none"
#   TLDRAW_BUN_CANDIDATES       Colon-separated paths to search for Bun
#   TLDRAW_INSTALLER_TEST       1 = enable TLDRAW_BUN_BASE, TLDRAW_BUN_SHA256, TLDRAW_BUN_ARCH
#   TLDRAW_BUN_BASE             Bun archive download base URL (requires TLDRAW_INSTALLER_TEST=1)
#   TLDRAW_BUN_SHA256           Expected SHA-256 for Bun archive (requires TLDRAW_INSTALLER_TEST=1)
#   TLDRAW_BUN_ARCH             Bun darwin asset suffix e.g. aarch64/x64 (requires TLDRAW_INSTALLER_TEST=1)
#
# This script is for bash (macOS /bin/bash 3.2 is enough). Under another shell, say so before anything else runs.
[ -n "${BASH_VERSION:-}" ] || {
  echo "Run this with bash, for example: curl -fsSL https://wpp-jamie-mills.github.io/tldraw-mcp-site/install.sh | bash" >&2
  exit 1
}
set -euo pipefail

# Default download base. Exactly one such line: the site's publish step and the contract tests read it.
SITE_BASE_DEFAULT="https://wpp-jamie-mills.github.io/tldraw-mcp-site"

APP_NAME="tldraw-mcp"
APP_TITLE="tldraw office"
# The mcpServers entry's name in claude_desktop_config.json. Claude Desktop names its log after it.
ENTRY_NAME="tldraw-office"
LAUNCHER_NAME="tldraw-office-mcp"
# The file that marks an install folder as ours, and the marker inside installed releases.
MARKER_NAME=".tldraw-mcp-home"
RELEASE_MARKER=".installed-release"
# The release files on the site (the CI publishes the same names).
RELEASE_FILE="latest.tar.gz"
RELEASE_SHA_FILE="latest.tar.gz.sha256"
RELEASE_VERSION_FILE="latest.version"
# Bun runs the server. Keep BUN_MIN equal to lib/run-mode.mjs MIN_BUN and BUN_VERSION equal to CI.
BUN_MIN="1.3.0"
BUN_VERSION="1.4.4"
BUN_SHA256_AARCH64="c240d7f0ccb90c263a849fcdb09b7ee62630d921348ed6aafda86b9d577bc510"
BUN_SHA256_X64="50a3491f73abc2fe81673171a85762d3bc2cc1680ccecadd983de99adf77977e"
BUN_SHA256_X64_BASELINE="d4a155adfbfd09155eb3ba05c9e3a544f39297d7a68616d3c7759f67ab5c47dc"
ENTRY_SYSTEM_PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
TEST_OVERRIDE_VARS="TLDRAW_INSTALL_BASE TLDRAW_INSTALL_TTY TLDRAW_INSTALL_NO_OPEN TLDRAW_INSTALL_CLAUDE_APP TLDRAW_CLAUDE_CONFIG TLDRAW_CLAUDE_LOGS TLDRAW_TLDRAW_APP TLDRAW_BREW TLDRAW_BUN_CANDIDATES TLDRAW_INSTALLER_TEST TLDRAW_BUN_BASE TLDRAW_BUN_SHA256 TLDRAW_BUN_ARCH"

# Colour only on a terminal, so agent and CI logs stay plain.
if [[ -t 1 && -t 2 ]]; then
  RED='\033[0;31m' GREEN='\033[0;32m' YELLOW='\033[1;33m' BLUE='\033[0;34m' NC='\033[0m'
else
  RED='' GREEN='' YELLOW='' BLUE='' NC=''
fi

# printf, not echo -e, so backslashes in paths are shown as typed.
print_error() { printf '%b✗ %s%b\n' "$RED" "$1" "$NC" >&2; }
print_success() { printf '%b✓ %s%b\n' "$GREEN" "$1" "$NC"; }
print_warning() { printf '%b⚠ %s%b\n' "$YELLOW" "$1" "$NC"; }
print_step() { printf '%b→ %s%b\n' "$BLUE" "$1" "$NC"; }
die() {
  print_error "$1"
  exit 1
}

# Run state, set by main.
TMP_DIR=""        # download and scratch folder (never inside the install folder)
BUILD_DIR=""      # the release folder being built; removed if the run stops before the swap
HAVE_TTY=false    # true when answers can be read (from file descriptor 3)
TTY_PATH=""
BASE=""
DIR=""
DATA_DIR=""
CUSTOM_DATA_DIR=""
LAUNCHER=""
CLAUDE_APP=""
TLDRAW_APP=""
CFG_PATH=""
CFG_PATH_DEFAULT=""
CFG_REAL=""
CFG_STATE=""
LOG_DIR=""
DIR_ARG=""
DATA_DIR_ARG=""
YES=false
INSTALL_BUN_OK=false
ALLOW_DOWNGRADE=false
NO_OPEN_FLAG=false
NO_INPUT=false
DRY_RUN=false
REPLACE_ENTRY=false
LOCK_HELD=false   # true while this run holds $DIR/.lock

cleanup() {
  # BUILD_DIR is only ever a folder this run created (mkdir fails if it exists).
  if [[ -n "$BUILD_DIR" && -d "$BUILD_DIR" ]]; then /bin/rm -rf "$BUILD_DIR"; fi
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then /bin/rm -rf "$TMP_DIR"; fi
  release_lock
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

# One install or uninstall at a time per folder: mkdir is atomic, so only one run can create $DIR/.lock. It holds this
# run's process id, so a lock left by a run that was killed outright can be told from a live one.
take_lock() {
  local lock="$DIR/.lock" pid="" tries=0
  while :; do
    if [[ -L "$lock" ]]; then
      die "$lock is a symbolic link; leaving it alone, so nothing was changed"
    fi
    if /bin/mkdir "$lock" 2>/dev/null; then
      LOCK_HELD=true
      break
    fi
    pid="$(/bin/cat "$lock/pid" 2>/dev/null || true)"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      die "Another $APP_NAME install or uninstall is running (process $pid), so nothing was changed. Wait for it to finish, then run this again"
    fi
    tries=$((tries + 1))
    # No process id yet: the other run may be between mkdir and writing it, so give it a moment.
    if [[ -z "$pid" && "$tries" -le 5 ]]; then
      /bin/sleep 0.2
      continue
    fi
    [[ "$tries" -le 8 ]] || die "Couldn't take the install lock $lock, so nothing was changed. If no install is running, remove that folder and run this again"
    [[ ! -L "$lock" ]] || die "$lock is a symbolic link; leaving it alone, so nothing was changed"
    # Stale: its run is gone. rmdir only removes an empty folder, so nothing else is deleted.
    /bin/rm -f "$lock/pid"
    /bin/rmdir "$lock" 2>/dev/null || true
  done
  printf '%s\n' "$$" >"$lock/pid"
}

release_lock() {
  if [[ "$LOCK_HELD" == true ]]; then
    /bin/rm -f "$DIR/.lock/pid"
    /bin/rmdir "$DIR/.lock" 2>/dev/null || true
    LOCK_HELD=false
  fi
}

usage() {
  /bin/cat <<'EOF'
tldraw-mcp installer (macOS, Claude Desktop)

Usage:
  curl -fsSL https://wpp-jamie-mills.github.io/tldraw-mcp-site/install.sh | bash
  curl -fsSL https://wpp-jamie-mills.github.io/tldraw-mcp-site/install.sh | bash -s -- --status
  curl -fsSL https://wpp-jamie-mills.github.io/tldraw-mcp-site/install.sh | bash -s -- --dry-run --no-input
  curl -fsSL https://wpp-jamie-mills.github.io/tldraw-mcp-site/install.sh | bash -s -- --no-input --yes

It downloads the latest release, checks its SHA-256, installs it in ~/.tldraw-mcp (using Bun), and adds or updates a
"tldraw-office" entry in Claude Desktop's config (asking first, keeping a backup). Running it again updates the install
and keeps your settings. It never quits Claude Desktop. The checksum comes from the same site as the release, so it
catches a damaged download, not a compromised site.

With no terminal (or with --no-input) and no --yes it asks nothing and changes nothing.

Options:
  --dir <path>       Install folder (default: ~/.tldraw-mcp, or TLDRAW_HOME). Must be new, empty, or a
                     tldraw-mcp install folder. Use the same folder when you update.
  --data-dir <path>  Data folder for settings, card tokens and update state (default:
                     ~/Library/Application Support/tldraw-mcp, or TLDRAW_MCP_DATA_DIR). If non-default, written
                     into the Claude Desktop entry's env as TLDRAW_MCP_DATA_DIR.
  --status           Print what is installed, the latest version, Bun, tldraw office, Claude Desktop's entry, the
                     entry server state, backup count, Ready (yes/no) and the one step left ("Next:"). Changes nothing.
  --uninstall        Remove the "tldraw-office" entry (only if it points to this install's launcher) and what the
                     installer put in the install folder (current, versions/, installed.version, its marker). Keeps
                     other entries and your data folder (~/Library/Application Support/tldraw-mcp), and prints how to
                     remove the data folder if desired. Asks first (with no terminal, add --yes). Quit Claude Desktop
                     (⌘Q) first.
  --install-bun      If Bun is missing, install it without asking: with Homebrew (brew install bun) on Apple silicon
                     if present, else Bun 1.4.4 from GitHub (checked against a SHA-256 pinned in this script) into
                     ~/.bun/bin. Shell profiles aren't changed; an existing Bun is never replaced.
  --allow-downgrade  Install the site's version even though a newer one is installed.
  --no-input         For agents and scripts: never read an answer. Nothing is asked, and nothing changes unless
                     --yes is also given.
  --dry-run          Download the release, check its SHA-256 and version, read Claude Desktop's config, print what a
                     real run would change (including replacing another server's entry or installing Bun) and exit 0.
                     Nothing is changed and nothing is asked.
  --replace-entry    Needed in addition to --yes to replace a "tldraw-office" entry that runs something else.
                     Without it, --yes stops before changing anything. Preserves any TLDRAW_* env variables on the
                     replaced entry (overwriting TLDRAW_MCP_DATA_DIR if --data-dir / TLDRAW_MCP_DATA_DIR is non-default).
  --no-open          Don't open Claude Desktop afterwards (it is only opened when it isn't running).
  --yes              Answer yes to installing, to adding the entry to Claude Desktop's config, and to uninstalling.
                     Installing Bun is a separate yes (--install-bun), and so is replacing another server's entry
                     (--replace-entry).
  --help             Show this help.

Claude Desktop's config is rewritten as JSON (2-space indent). Every other key and server is kept; keys made only
of digits move first, numbers beyond 2^53 lose precision, and a number too big for JavaScript (1e400) becomes null.
A backup (claude_desktop_config.json.bak-<UTC>-<n>, mode 0600, the 3 newest kept) may hold old keys: remove it when
you don't need it.

Environment overrides:
  TLDRAW_HOME, TLDRAW_MCP_DATA_DIR, TLDRAW_INSTALL_BASE, TLDRAW_INSTALL_TTY, TLDRAW_INSTALL_NO_OPEN,
  TLDRAW_INSTALL_CLAUDE_APP, TLDRAW_CLAUDE_CONFIG, TLDRAW_CLAUDE_LOGS, TLDRAW_TLDRAW_APP, TLDRAW_BREW,
  TLDRAW_BUN_CANDIDATES, and (gated by TLDRAW_INSTALLER_TEST=1) TLDRAW_BUN_BASE, TLDRAW_BUN_SHA256,
  TLDRAW_BUN_ARCH. Test overrides print "test override in use: NAME".
EOF
}

# ---- Small helpers ----

lowercase() { printf '%s' "$1" | /usr/bin/tr '[:upper:]' '[:lower:]'; }

# Physical path of $1 with symlinks resolved in the part that already exists (and up to 20 hops on symlinks),
# so folder checks can't be dodged with symlinks, double slashes or a different spelling.
canonical_path() {
  local path="$1" rest="" dir target hops=0
  while [[ ! -d "$path" ]]; do
    if [[ -L "$path" ]]; then
      if [[ "$hops" -ge 20 ]]; then return 1; fi
      target="$(/usr/bin/readlink "$path" 2>/dev/null || true)"
      if [[ -n "$target" ]]; then
        [[ "$target" == /* ]] || target="${path%/*}/$target"
        path="$target"
        hops=$((hops + 1))
        continue
      fi
    fi
    rest="/${path##*/}$rest"
    [[ "${path%/*}" != "$path" ]] || return 1
    path="${path%/*}"
    [[ -n "$path" ]] || path="/"
  done
  dir="$(cd -P "$path" 2>/dev/null && pwd -P)" || return 1
  [[ "$dir" != "/" ]] || dir=""
  printf '%s%s\n' "$dir" "$rest"
}

# SHA-256 of a file, hashed from stdin (shasum escapes odd file names and prefixes the hash with a backslash).
sha256_of() { /usr/bin/shasum -a 256 <"$1" | /usr/bin/awk '{ print $1 }'; }

is_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; }

# Prints -1, 0 or 1 for SemVer version $1 compared with $2.
ver_cmp() {
  /usr/bin/awk -v a="$1" -v b="$2" '
    function cmp(x, y) { return (x > y) ? 1 : (x < y) ? -1 : 0 }
    BEGIN {
      ac = a; ap = ""; if (index(a, "-") > 0) { ac = substr(a, 1, index(a, "-") - 1); ap = substr(a, index(a, "-") + 1) }
      bc = b; bp = ""; if (index(b, "-") > 0) { bc = substr(b, 1, index(b, "-") - 1); bp = substr(b, index(b, "-") + 1) }
      na = split(ac, x, "."); nb = split(bc, y, "."); n = (nb > na ? nb : na)
      for (i = 1; i <= n; i++) {
        d = cmp(x[i] + 0, y[i] + 0)
        if (d != 0) { print d; exit }
      }
      if (ap == "" && bp == "") { print 0; exit }
      if (ap == "") { print 1; exit }
      if (bp == "") { print -1; exit }
      npa = split(ap, px, "."); npb = split(bp, py, "."); np = (npb > npa ? npb : npa)
      for (i = 1; i <= np; i++) {
        if (i > npa) { print -1; exit }
        if (i > npb) { print 1; exit }
        xnum = (px[i] ~ /^[0-9]+$/); ynum = (py[i] ~ /^[0-9]+$/)
        if (xnum && ynum) d = cmp(px[i] + 0, py[i] + 0)
        else if (xnum) d = -1
        else if (ynum) d = 1
        else d = cmp(px[i], py[i])
        if (d != 0) { print d; exit }
      }
      print 0
    }'
}

# Succeeds when version $1 (X.Y.Z; anything after - or + ignored) is at least $2.
version_at_least() {
  /usr/bin/awk -v a="${1%%[-+]*}" -v b="$2" 'BEGIN {
    if (a !~ /^[0-9]+(\.[0-9]+)*$/) exit 1
    n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
    exit 0
  }'
}

# The version field in a package.json ($1), or nothing.
pkg_version() {
  [[ -f "$1" && -r "$1" ]] || return 0
  osascript -l JavaScript - "$1" <<'JXA' 2>/dev/null || true
ObjC.import("Foundation");
function run(argv) {
  const text = $.NSString.stringWithContentsOfFileEncodingError(
    $(argv[0]).stringByResolvingSymlinksInPath,
    $.NSUTF8StringEncoding,
    null,
  );
  if (text.isNil()) return "";
  try {
    const v = JSON.parse(text.js).version;
    return typeof v === "string" ? v.trim() : "";
  } catch (e) {
    return "";
  }
}
JXA
}

# A random suffix for names that must be unique.
# (The pipe's tr gets SIGPIPE when head is done; || true keeps pipefail from stopping the script.)
rand_suffix() { printf '%s' "$(LC_ALL=C /usr/bin/tr -dc 'a-z0-9' </dev/urandom | /usr/bin/head -c 8 || true)"; }

ensure_tmp() {
  [[ -n "$TMP_DIR" ]] || TMP_DIR="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/tldraw-mcp-install.XXXXXX")" || die "Couldn't create a temporary folder"
}

# ---- Questions: answers come from the terminal (not stdin, which is the script under curl | bash), on fd 3 ----

can_answer() { [[ "$TTY_PATH" != /dev/null ]] && { : <"$TTY_PATH"; } 2>/dev/null; }

# Opens fd 3 on the terminal once, when there is one.
open_tty() {
  if can_answer && { exec 3<"$TTY_PATH"; } 2>/dev/null; then HAVE_TTY=true; fi
}

ask_yes_no() {
  local reply=""
  [[ "$HAVE_TTY" == true ]] || return 1
  printf '%s [y/N] ' "$1" >&2
  read -r reply <&3 || return 1
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# ---- Network: https only, TLS 1.2+, with timeouts; loopback / test bases are the only exceptions ----

# Is $1 an allowed base URL? https always; http://127.0.0.1, http://localhost and file:// only when the override
# named in $2 is in use (and TLDRAW_INSTALLER_TEST=1 for TLDRAW_BUN_BASE).
base_allowed() {
  local url="$1" override="$2"
  [[ "$url" == https://* ]] && return 0
  [[ -n "${!override+x}" ]] || return 1
  if [[ "$override" == TLDRAW_BUN_BASE && "${TLDRAW_INSTALLER_TEST:-}" != "1" ]]; then
    return 1
  fi
  [[ "$url" == file://* ]] && return 0
  [[ "$url" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?(/[^@]*)?$ ]]
}

# curl_get <url> <output file> <max seconds>
curl_get() {
  local url="$1" out="$2" max="$3"
  if [[ "$url" == https://* ]]; then
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --connect-timeout 10 --max-time "$max" \
      --silent --show-error --location --max-redirs 5 --output "$out" "$url"
  elif [[ "$url" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?(/[^@]*)?$ ]]; then
    curl --proto '=http' --fail --connect-timeout 10 --max-time "$max" --silent --show-error --output "$out" "$url"
  elif [[ "$url" == file://* ]] && { [[ -n "${TLDRAW_INSTALL_BASE+x}" ]] || [[ "${TLDRAW_INSTALLER_TEST:-}" == "1" && -n "${TLDRAW_BUN_BASE+x}" ]]; }; then
    curl --proto '=file' --fail --connect-timeout 10 --max-time "$max" --silent --show-error --output "$out" "$url"
  else
    return 1
  fi
}

# The site's latest.version, strict semver, at most 64 bytes. Prints it, or nothing. $1 = base, $2 = output file.
fetch_latest_version() {
  local file="$2" line size
  [[ -n "$1" ]] || return 0
  curl_get "$1/$RELEASE_VERSION_FILE" "$file" 10 2>/dev/null || return 0
  size="$(/usr/bin/wc -c <"$file" | /usr/bin/tr -d ' ')"
  [[ "$size" -le 64 ]] || return 0
  line="$(/usr/bin/awk 'NR == 1 { sub(/[ \t\r]+$/, ""); print }' "$file")"
  if is_version "$line"; then printf '%s\n' "$line"; fi
}

# ---- Bun ----

# Bun's release asset for this Mac: Apple silicon (also under Rosetta), else Intel with AVX2, else Intel baseline.
# TLDRAW_BUN_ARCH overrides it in tests when TLDRAW_INSTALLER_TEST=1.
bun_asset() {
  if [[ "${TLDRAW_INSTALLER_TEST:-}" == "1" && -n "${TLDRAW_BUN_ARCH:-}" ]]; then
    printf 'bun-darwin-%s\n' "$TLDRAW_BUN_ARCH"
    return 0
  fi
  if [[ "$(uname -m)" == arm64 || "$(/usr/sbin/sysctl -n sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
    echo bun-darwin-aarch64
  elif [[ "$(/usr/sbin/sysctl -n machdep.cpu.leaf7_features 2>/dev/null || true)" == *AVX2* ]]; then
    echo bun-darwin-x64
  else
    echo bun-darwin-x64-baseline
  fi
}

# The Bun the entry runs with, or nothing: TLDRAW_BUN_CANDIDATES (colon-separated), else Bun on PATH and the places
# bin/tldraw-office-mcp looks. Always succeeds.
find_bun() {
  local candidates=() candidate
  if [[ -n "${TLDRAW_BUN_CANDIDATES+set}" ]]; then
    IFS=: read -r -a candidates <<<"$TLDRAW_BUN_CANDIDATES"
  else
    candidates=("$(command -v bun 2>/dev/null || true)" /opt/homebrew/bin/bun /usr/local/bin/bun "${HOME%/}/.bun/bin/bun")
  fi
  [[ ${#candidates[@]} -gt 0 ]] || return 0
  for candidate in "${candidates[@]}"; do
    if [[ -n "$candidate" && -f "$candidate" && -x "$candidate" ]]; then
      [[ "$candidate" == /* ]] || candidate="$(cd "$(dirname "$candidate")" && pwd -P)/${candidate##*/}"
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 0
}

bun_version() { "$1" --version 2>/dev/null | /usr/bin/head -n 1 | /usr/bin/tr -d '[:space:]' || true; }

# Homebrew's brew, or nothing. TLDRAW_BREW names one (tests; "none" or empty means none). Always succeeds.
# Only on Apple silicon: Homebrew has no Bun bottle for Intel Macs, so it would build Bun from source.
find_brew() {
  local candidate
  if [[ -n "${TLDRAW_BREW+set}" ]]; then
    if [[ -n "$TLDRAW_BREW" && "$TLDRAW_BREW" != none && -x "$TLDRAW_BREW" ]]; then printf '%s\n' "$TLDRAW_BREW"; fi
    return 0
  fi
  [[ "$(bun_asset)" == bun-darwin-aarch64 ]] || return 0
  for candidate in "$(command -v brew 2>/dev/null || true)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 0
}

# How install_bun would install Bun, in words that follow "install Bun" in the question and refusal.
bun_install_how() {
  if [[ -n "$(find_brew)" ]]; then
    echo "with Homebrew (brew install bun)"
  else
    echo "from Bun's GitHub release (version $BUN_VERSION, checked against its SHA-256) into ~/.bun/bin"
  fi
}

# Installs Bun (only after consent or --install-bun): Homebrew on Apple Silicon if present, else pinned GitHub
# release at BUN_VERSION verified by SHA-256 and unzip -Z1 structure before extraction into ~/.bun/bin.
# Never edits shell profiles and never replaces an existing Bun.
install_bun() {
  local brew asset expected base url tmp actual listing bin="${HOME%/}/.bun/bin"
  brew="$(find_brew)"
  if [[ -n "$brew" ]]; then
    print_step "Installing Bun with Homebrew (brew install bun)..."
    "$brew" install bun || {
      print_error "brew install bun failed (its output is above)"
      return 1
    }
    return 0
  fi
  asset="$(bun_asset)"
  case "$asset" in
    bun-darwin-aarch64) expected="$BUN_SHA256_AARCH64" ;;
    bun-darwin-x64) expected="$BUN_SHA256_X64" ;;
    bun-darwin-x64-baseline) expected="$BUN_SHA256_X64_BASELINE" ;;
    *)
      print_error "Bun has no release for this Mac ($asset)"
      return 1
      ;;
  esac
  base="https://github.com/oven-sh/bun/releases/download/bun-v$BUN_VERSION"
  if [[ "${TLDRAW_INSTALLER_TEST:-}" == "1" ]]; then
    [[ -z "${TLDRAW_BUN_BASE:-}" ]] || base="$TLDRAW_BUN_BASE"
    [[ -z "${TLDRAW_BUN_SHA256:-}" ]] || expected="$TLDRAW_BUN_SHA256"
  fi
  base_allowed "$base" TLDRAW_BUN_BASE || {
    print_error "TLDRAW_BUN_BASE must be https, or http://127.0.0.1, http://localhost or file:// with TLDRAW_INSTALLER_TEST=1"
    return 1
  }
  url="${base%/}/$asset.zip"
  if [[ -e "$bin/bun" || -L "$bin/bun" ]]; then
    print_error "$bin/bun is there already but isn't a usable Bun $BUN_MIN or later; leaving it alone (update it with: $bin/bun upgrade)"
    return 1
  fi
  print_step "Installing Bun $BUN_VERSION from Bun's GitHub release into ~/.bun/bin..."
  ensure_tmp
  tmp="$(/usr/bin/mktemp -d "$TMP_DIR/bun.XXXXXX")" || return 1
  if ! curl_get "$url" "$tmp/bun.zip" 300; then
    print_error "Download failed: $url"
    return 1
  fi
  actual="$(sha256_of "$tmp/bun.zip")"
  if [[ "$actual" != "$expected" ]]; then
    print_error "Bun's checksum doesn't match — Bun wasn't installed"
    print_error "Expected: $expected"
    print_error "Got:      $actual"
    return 1
  fi
  # The zip must hold only the asset folder and its bun binary, nothing else.
  listing="$(/usr/bin/unzip -Z1 "$tmp/bun.zip" 2>/dev/null | LC_ALL=C /usr/bin/sort | /usr/bin/tr '\n' ' ' || true)"
  if [[ "$listing" != "$asset/ $asset/bun " ]]; then
    print_error "Bun's release doesn't hold just $asset/bun, so it wasn't installed"
    return 1
  fi
  if ! /usr/bin/unzip -q -o "$tmp/bun.zip" "$asset/bun" -d "$tmp" 2>/dev/null || [[ -L "$tmp/$asset/bun" || ! -f "$tmp/$asset/bun" ]]; then
    print_error "Couldn't unpack $asset/bun from Bun's release"
    return 1
  fi
  if ! { /bin/mkdir -p "$bin" && /usr/bin/install -m 755 "$tmp/$asset/bun" "$bin/.bun.$$" && /bin/mv -f "$bin/.bun.$$" "$bin/bun"; }; then
    /bin/rm -f "$bin/.bun.$$"
    print_error "Couldn't put Bun in $bin"
    return 1
  fi
  print_success "Installed Bun $(bun_version "$bin/bun") in $bin (your shell profiles weren't changed)"
}

# ---- Claude Desktop's config ----

# Whether a file can be read: "ok", "missing" (provably not there) or "unreadable" (behind an unreadable folder or link).
# Follows links (at most 20). Always succeeds.
probe() {
  local p="$1" n="${2:-0}" t parent up
  if [[ -e "$p" ]]; then
    if [[ -d "$p" ]]; then
      if [[ -r "$p" && -x "$p" ]]; then echo ok; else echo unreadable; fi
    elif [[ -r "$p" ]]; then
      echo ok
    else
      echo unreadable
    fi
    return 0
  fi
  if [[ -L "$p" ]]; then
    if [[ "$n" -ge 20 ]] || ! t="$(/usr/bin/readlink "$p" 2>/dev/null)"; then
      echo unreadable
      return 0
    fi
    [[ "$t" == /* ]] || t="${p%/*}/$t"
    probe "$t" $((n + 1))
    return 0
  fi
  parent="${p%/*}"
  [[ -n "$parent" ]] || parent=/
  if [[ "$parent" == "$p" ]]; then
    echo missing
    return 0
  fi
  if [[ -d "$parent" && -x "$parent" ]]; then
    echo missing
    return 0
  fi
  up="$(probe "$parent" "$n")"
  if [[ "$up" == missing || ("$up" == ok && ! -d "$parent") ]]; then echo missing; else echo unreadable; fi
}

# The config followed through symbolic links (at most 20 hops), so it is read and changed where it really is
# and the link stays. Prints the real file's path and succeeds; or prints where it stopped and fails for a loop,
# more than 20 links, or a dangling link.
config_target() {
  local p="$1" t n=0
  while [[ -L "$p" ]]; do
    if [[ "$n" -ge 20 ]] || ! t="$(/usr/bin/readlink "$p")"; then
      printf '%s\n' "$p"
      return 1
    fi
    [[ "$t" == /* ]] || t="$(dirname "$p")/$t"
    p="$t"
    n=$((n + 1))
  done
  printf '%s\n' "$p"
  if [[ "$n" -gt 0 && ! -e "$p" ]]; then return 1; fi
  return 0
}

# Reads or changes the entry in Claude Desktop's config, with JavaScript for Automation (no jq, node or python).
# Every value reaches the script through run(argv), never pasted into its text.
#   entry_config state    <config> <launcher> -> missing | unreadable | encoding | invalid | none | ours | other | error
#   entry_config data-dir <config> <launcher> -> unset | set:<raw TLDRAW_MCP_DATA_DIR string> | invalid | error
#   entry_config inspect  <config> <launcher> -> command=<cmd>, drop=<non-TLDRAW_* env key name> (names only)
#   entry_config add      <config> <launcher> <bun_dir> <data_dir_to_set> <clear_data_dir> <out>
#   entry_config remove   <config> <launcher> <out>
entry_config() {
  osascript -l JavaScript - "$ENTRY_NAME" "$ENTRY_SYSTEM_PATH" "$@" <<'JXA' 2>/dev/null || echo error
ObjC.import("Foundation");
const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const clean = (s) => String(s).replace(/[\u0000-\u001f\u007f]/g, "?").slice(0, 300);
function run(argv) {
  const [name, systemPath, action, path, launcher] = argv;
  let config = {};
  if ($.NSFileManager.defaultManager.fileExistsAtPath(path)) {
    const data = $.NSData.dataWithContentsOfFile(path);
    if (data.isNil()) return "unreadable";
    const text = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding);
    if (text.isNil()) return "encoding";
    try {
      config = JSON.parse(text.js);
    } catch (e) {
      return "invalid";
    }
    if (!isObject(config)) return "invalid";
  } else if (action === "state") {
    return "missing";
  }
  if (config.mcpServers !== undefined && !isObject(config.mcpServers)) return "invalid";
  const servers = config.mcpServers || {};
  const entry = servers[name];
  const ours = isObject(entry) && entry.command === launcher;
  const envOf = (e) => (isObject(e) && isObject(e.env) ? e.env : {});
  const dataDirOf = (e) => {
    const env = envOf(e);
    return Object.prototype.hasOwnProperty.call(env, "TLDRAW_MCP_DATA_DIR") &&
      typeof env.TLDRAW_MCP_DATA_DIR === "string"
      ? env.TLDRAW_MCP_DATA_DIR
      : null;
  };
  if (action === "state") return entry === undefined ? "none" : ours ? "ours" : "other";
  if (action === "data-dir") {
    if (entry === undefined) return "unset";
    const dd = dataDirOf(entry);
    return dd === null || dd.trim() === "" ? "unset" : "set:" + dd;
  }
  if (action === "inspect") {
    const lines = [];
    if (entry !== undefined && !ours) {
      lines.push("command=" + (isObject(entry) && typeof entry.command === "string" ? clean(entry.command) : "(not a path)"));
      const env = envOf(entry);
      Object.keys(env)
        .filter((k) => !/^TLDRAW_/.test(k))
        .forEach((k) => lines.push("drop=" + clean(k)));
    }
    return lines.join("\n");
  }
  let out;
  if (action === "remove") {
    if (entry === undefined) return "unchanged";
    if (!ours) return "other";
    delete servers[name];
    out = argv[5];
  } else if (action === "add") {
    const bunDir = argv[5] || "";
    const dataDirToSet = argv[6] || "";
    const clearDataDir = argv[7] === "1";
    out = argv[8];
    if (ours) {
      const existingDir = dataDirOf(entry);
      if (!dataDirToSet || (existingDir !== null && existingDir.trim() !== "")) return "unchanged";
      const nextEnv = { ...envOf(entry), TLDRAW_MCP_DATA_DIR: dataDirToSet };
      servers[name] = { ...entry, env: nextEnv };
    } else {
      const dirs = [bunDir, ...systemPath.split(":")];
      const newPath = dirs.filter((d, i) => d && dirs.indexOf(d) === i).join(":");
      const nextEnv = { MCP_RUN_MODE: "config", PATH: newPath };
      if (isObject(entry) && isObject(entry.env)) {
        for (const k of Object.keys(entry.env)) {
          if (clearDataDir && k === "TLDRAW_MCP_DATA_DIR") continue;
          if (/^TLDRAW_/.test(k) && typeof entry.env[k] === "string") {
            nextEnv[k] = entry.env[k];
          }
        }
      }
      if (dataDirToSet) nextEnv.TLDRAW_MCP_DATA_DIR = dataDirToSet;
      servers[name] = { command: launcher, args: [], env: nextEnv };
    }
    config.mcpServers = servers;
  } else {
    return "error";
  }
  const ok = $(JSON.stringify(config, null, 2) + "\n").writeToFileAtomicallyEncodingError(
    out,
    false,
    $.NSUTF8StringEncoding,
    null,
  );
  return ok ? "changed" : "error";
}
JXA
}

# Sets CFG_PATH, CFG_REAL and CFG_STATE: ours, other, none, missing, invalid, unreadable, encoding or link.
resolve_config() {
  CFG_PATH="$CFG_PATH_DEFAULT"
  if CFG_REAL="$(config_target "$CFG_PATH")"; then
    case "$(probe "$CFG_REAL")" in
      missing) CFG_STATE=missing ;;
      unreadable) CFG_STATE=unreadable ;;
      *) CFG_STATE="$(entry_config state "$CFG_REAL" "$LAUNCHER")" ;;
    esac
    [[ "$CFG_STATE" != error ]] || CFG_STATE=unreadable
  else
    CFG_STATE="link"
  fi
}

# Prints why the real config file ($1) can't be changed (read-only, or its immutable flag is set), or nothing.
config_locked_reason() {
  local flags
  [[ -f "$1" ]] || return 0
  if [[ ! -w "$1" ]]; then
    echo "it is read-only"
    return 0
  fi
  flags="$(/usr/bin/stat -f '%Sf' "$1" 2>/dev/null || true)"
  case ",$flags," in *,uchg,* | *,schg,* | *,uappnd,* | *,sappnd,*) echo "it is locked (flags: $flags)" ;; esac
  return 0
}

# Why the config can't be used, for messages. $1 = its state.
config_problem() {
  case "$1" in
    invalid) echo "Claude Desktop's config can't be read as JSON" ;;
    encoding) echo "Claude Desktop's config isn't UTF-8 text, so it can't be read safely" ;;
    link) echo "Claude Desktop's config is a link that can't be followed (a loop, more than 20 links in a row, or a link to nothing)" ;;
    *) echo "Claude Desktop's config can't be read (check its permissions, and its folder's)" ;;
  esac
}

# A string as a JSON string literal.
json_string() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  printf '"%s"' "$s"
}

entry_path() {
  local d out="" seen=":"
  for d in "$1" /opt/homebrew/bin /usr/local/bin /usr/bin /bin /usr/sbin /sbin; do
    [[ -n "$d" && "$seen" != *":$d:"* ]] || continue
    out="${out:+$out:}$d"
    seen="$seen$d:"
  done
  printf '%s\n' "$out"
}

entry_env_json() {
  local p_json d_json
  p_json="$(json_string "$(entry_path "$1")")"
  if [[ -n "${2:-}" ]]; then
    d_json="$(json_string "$2")"
    printf '{ "MCP_RUN_MODE": "config", "PATH": %s, "TLDRAW_MCP_DATA_DIR": %s }\n' "$p_json" "$d_json"
  else
    printf '{ "MCP_RUN_MODE": "config", "PATH": %s }\n' "$p_json"
  fi
}

# The config's backups, newest name first (names carry a UTC time, then mktemp suffix). $1 = real config file.
list_backups() {
  local f
  for f in "$1".bak-[0-9]*T[0-9]*Z-*; do
    if [[ -f "$f" ]]; then printf '%s\n' "$f"; fi
  done | /usr/bin/sort -r
  return 0
}

# Makes a backup of the real config ($1): a unique .bak-<UTC>-<random>, filled with cat (not cp -p, which would copy
# an immutable flag onto the backup), mode 0600, keeping the 3 newest (the new one always stays). Prints its path.
backup_config() {
  local cfg="$1" bak old kept=0
  bak="$(/usr/bin/mktemp "$cfg.bak-$(/bin/date -u '+%Y%m%dT%H%M%SZ')-XXXXXX")" || return 1
  if ! /bin/cat "$cfg" >"$bak" || ! /bin/chmod 600 "$bak"; then
    /bin/rm -f "$bak"
    return 1
  fi
  while IFS= read -r old; do
    [[ -n "$old" && "$old" != "$bak" ]] || continue
    kept=$((kept + 1))
    if [[ "$kept" -gt 2 ]]; then /bin/rm -f "$old"; fi
  done <<<"$(list_backups "$cfg")"
  printf '%s\n' "$bak"
}

# Adds or removes our entry ($1 = add | remove) safely under umask 077, keeping the original file mode (0600 for new),
# verifying hash unchanged across JXA edit, and creating a cat-based 0600 backup (capped at 3). Prints backup path.
write_config() {
  local action="$1" bun_dir="${2:-}" data_to_set="${3:-}" cfg="$CFG_REAL" dir new result want backup="" mode=600 old_umask
  local before_hash="absent" after_hash="absent"
  old_umask="$(umask)"
  umask 077
  dir="$(dirname "$cfg")"
  if ! /bin/mkdir -p "$dir" || ! new="$(/usr/bin/mktemp "$dir/.claude_desktop_config.json.tldraw-mcp.XXXXXX")"; then
    umask "$old_umask"
    print_error "Couldn't write beside $cfg; it wasn't changed"
    return 1
  fi
  if [[ -f "$cfg" ]]; then before_hash="$(sha256_of "$cfg")"; fi
  if [[ "$action" == add ]]; then
    local clear_dd=0
    if [[ -n "${DATA_DIR_ARG:-${TLDRAW_MCP_DATA_DIR:-}}" && -z "$CUSTOM_DATA_DIR" ]]; then clear_dd=1; fi
    result="$(entry_config add "$cfg" "$LAUNCHER" "$bun_dir" "$data_to_set" "$clear_dd" "$new")"
    want=ours
  else
    result="$(entry_config remove "$cfg" "$LAUNCHER" "$new")"
    want=none
  fi
  if [[ "$result" == unchanged ]]; then
    /bin/rm -f "$new"
    umask "$old_umask"
    printf '\n'
    return 0
  fi
  if [[ "$result" != changed || "$(entry_config state "$new" "$LAUNCHER")" != "$want" ]]; then
    /bin/rm -f "$new"
    umask "$old_umask"
    print_error "Couldn't prepare the new config ($result); $cfg wasn't changed"
    return 1
  fi
  if [[ -f "$cfg" ]]; then after_hash="$(sha256_of "$cfg")"; fi
  if [[ "$after_hash" != "$before_hash" ]]; then
    /bin/rm -f "$new"
    umask "$old_umask"
    print_error "Claude Desktop's config changed while this ran; $cfg wasn't changed"
    return 1
  fi
  if [[ -f "$cfg" ]]; then
    if ! mode="$(/usr/bin/stat -L -f '%Lp' "$cfg")" || ! backup="$(backup_config "$cfg")"; then
      /bin/rm -f "$new"
      umask "$old_umask"
      print_error "Couldn't back up $cfg; it wasn't changed"
      return 1
    fi
  fi
  if ! /bin/chmod "$mode" "$new" || ! /bin/mv -f "$new" "$cfg"; then
    /bin/rm -f "$new"
    umask "$old_umask"
    print_error "Couldn't write $cfg${backup:+ (its backup: $backup)}"
    return 1
  fi
  umask "$old_umask"
  printf '%s\n' "$backup"
}

# The entry as JSON, for adding it by hand. $1 = bun folder, $2 = custom data dir (or empty).
print_entry_by_hand() {
  local env_json
  env_json="$(entry_env_json "$1" "${2:-}")"
  echo "To add it yourself: back up $CFG_PATH, put this inside its \"mcpServers\" object, then quit and reopen"
  echo "Claude Desktop:"
  echo ""
  echo "  $(json_string "$ENTRY_NAME"): {"
  echo "    \"command\": $(json_string "$LAUNCHER"),"
  echo "    \"args\": [],"
  echo "    \"env\": $env_json"
  echo "  }"
  echo ""
  echo "For Claude Code instead: claude mcp add --scope user $ENTRY_NAME -- $(q_launcher)"
}

# ---- Folders, path safety & versions ----

# Normalized lexical data dir matching lib/run-mode.mjs normalizeDataDir (trims, expands ~, rejects ${...} / .. / relative),
# or empty if invalid.
normalise_data_dir() {
  local d="$1" part parts=() out=()
  d="${d#"${d%%[![:space:]]*}"}"
  d="${d%"${d##*[![:space:]]}"}"
  if [[ -z "$d" || "$d" == *'${'* ]]; then return 0; fi
  local check_slashes="${d//\\//}"
  case "/$check_slashes/" in */../*) return 0 ;; esac
  if [[ "$d" == \~ || "$d" == \~/* ]]; then d="${HOME%/}${d:1}"; fi
  [[ "$d" == /* ]] || return 0
  check_slashes="${d//\\//}"
  case "/$check_slashes/" in */../*) return 0 ;; esac
  IFS=/ read -r -a parts <<<"$d"
  for part in "${parts[@]}"; do
    case "$part" in
      '' | .) ;;
      ..) return 0 ;;
      *) out+=("$part") ;;
    esac
  done
  if [[ ${#out[@]} -eq 0 ]]; then echo /; else printf '/%s' "${out[@]}"; echo; fi
}

# Validates a user-chosen install or data folder path ($1 = raw, $2 = human label). Prints normalized path.
validate_safe_dir() {
  local raw="$1" label="$2" dir canon canon_home canon_p p user_tmp
  if [[ "$raw" == \~ || "$raw" == \~/* ]]; then raw="${HOME%/}${raw:1}"; fi
  [[ -n "$raw" ]] || die "The $label can't be empty"
  [[ "$raw" != "/" ]] || die "The $label can't be /"
  dir="$raw"
  while [[ "$dir" == */ && "$dir" != "/" ]]; do dir="${dir%/}"; done
  [[ "$dir" != "/" ]] || die "The $label can't be /"
  [[ "$dir" == /* ]] || die "The $label must be an absolute path: $dir"
  case "/$dir/" in */../* | */./*) die "The $label can't contain . or .. parts: $dir" ;; esac
  [[ ! -L "$dir" ]] || die "The $label can't be a symbolic link: $dir"
  canon="$(canonical_path "$dir")" || die "Can't resolve the $label: $dir"
  canon="$(lowercase "$canon")"
  canon_home="$(canonical_path "$HOME")" || die "Can't resolve your home folder"
  canon_home="$(lowercase "$canon_home")"
  [[ "$canon" != "$canon_home" ]] || die "Your home folder itself can't be the $label"
  [[ "$canon_home/" != "$canon/"* ]] || die "The $label can't be a folder that holds your home folder: $dir"
  user_tmp="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)"
  if [[ -n "$user_tmp" ]]; then
    user_tmp="${user_tmp%/}"
    user_tmp="$(canonical_path "$user_tmp")" || user_tmp=""
    user_tmp="$(lowercase "$user_tmp")"
  fi
  if [[ -n "$user_tmp" && "$canon" == "$user_tmp" ]]; then
    die "The $label can't be a system temp root: $dir"
  fi
  if [[ -z "$user_tmp" || "$user_tmp" == "/" || "$canon" != "$user_tmp/"* ]]; then
    for p in /Applications /System /Library /usr /bin /sbin /etc /private/etc /var /opt; do
      [[ -e "$p" ]] || continue
      canon_p="$(canonical_path "$p")" || continue
      canon_p="$(lowercase "$canon_p")"
      if [[ "$canon" == "$canon_p" || "$canon" == "$canon_p/"* ]]; then
        die "The $label can't be in a system location: $dir"
      fi
    done
  fi
  printf '%s\n' "$dir"
}

resolve_dir() {
  local raw="${DIR_ARG:-${TLDRAW_HOME:-}}"
  [[ -n "$raw" ]] || raw="${HOME%/}/.tldraw-mcp"
  DIR="$(validate_safe_dir "$raw" "install folder")"
  LAUNCHER="$DIR/current/bin/$LAUNCHER_NAME"
}

resolve_data_dir() {
  local default_dir="${HOME%/}/Library/Application Support/tldraw-mcp"
  local raw="${DATA_DIR_ARG:-${TLDRAW_MCP_DATA_DIR:-}}"
  local resolved canon_data canon_default
  if [[ -z "$raw" ]]; then
    DATA_DIR="$(validate_safe_dir "$default_dir" "data folder")"
    CUSTOM_DATA_DIR=""
    return 0
  fi
  resolved="$(validate_safe_dir "$raw" "data folder")"
  canon_data="$(lowercase "$(canonical_path "$resolved")")"
  canon_default="$(lowercase "$(canonical_path "$default_dir")")"
  if [[ "$canon_data" == "$canon_default" ]]; then
    DATA_DIR="$default_dir"
    CUSTOM_DATA_DIR=""
  else
    DATA_DIR="$resolved"
    CUSTOM_DATA_DIR="$resolved"
  fi
}

# The install folder must be new, empty, or ours; `current` must be a link. Dies otherwise. Changes nothing.
check_folder() {
  [[ ! -L "$DIR" ]] || die "$DIR is a symbolic link; leaving it alone, so nothing was changed"
  if [[ -e "$DIR" && ! -d "$DIR" ]]; then die "Not a folder: $DIR"; fi
  if [[ -d "$DIR" ]]; then
    [[ ! -L "$DIR/.lock" ]] || die "$DIR/.lock is a symbolic link; leaving it alone, so nothing was changed"
    if [[ ! -e "$DIR/$MARKER_NAME" && -n "$(/usr/bin/find "$DIR" -mindepth 1 -maxdepth 1 ! -name .DS_Store ! -name .lock 2>/dev/null)" ]]; then
      die "That folder isn't empty and isn't a $APP_NAME install folder, so nothing was changed: $DIR"
    fi
    [[ -w "$DIR" ]] || die "That folder isn't writable: $DIR"
    if [[ -e "$DIR/current" && ! -L "$DIR/current" ]]; then
      die "$DIR/current is not a link, so nothing was changed. Remove it or use another folder"
    fi
    if [[ -L "$DIR/versions" ]]; then die "$DIR/versions is a link; leaving it alone, so nothing was changed"; fi
  fi
}

# The data folder must not be a symlink or non-directory, and must be writable if it exists. Changes nothing.
check_entry_root() {
  [[ ! -L "$DATA_DIR" ]] || die "$DATA_DIR is a symbolic link; leaving it alone, so nothing was changed"
  if [[ -e "$DATA_DIR" && ! -d "$DATA_DIR" ]]; then die "Not a folder: $DATA_DIR"; fi
  if [[ -d "$DATA_DIR" && ! -w "$DATA_DIR" ]]; then die "That folder isn't writable: $DATA_DIR"; fi
}

# The version installed (from current/package.json), or nothing.
installed_version() {
  local v
  v="$(pkg_version "$DIR/current/package.json")"
  if is_version "$v"; then printf '%s\n' "$v"; fi
}

# Is a version folder's tree in use by a running process? $1 = its folder name.
version_in_use() {
  local spelling physical="" pattern
  spelling="$DIR/versions/$1/"
  physical="$(cd -P "$DIR" 2>/dev/null && pwd -P)" || physical=""
  for pattern in "$spelling" ${physical:+"$physical/versions/$1/"}; do
    pattern="$(printf '%s' "$pattern" | /usr/bin/sed 's/[][\.*^$(){}?+|]/\\&/g')"
    if pgrep -f "$pattern" >/dev/null 2>&1; then return 0; fi
  done
  return 1
}

folder_version() {
  if [[ "$1" =~ ^([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?) ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; fi
}

# Prunes versions/ to the new folder ($1, version $2), the rollback ($3) and any folder a running process still uses.
prune_versions() {
  local keep_name="$1" keep_ver="$2" old_name="${3:-}" n v previous="" previous_ver=""
  if [[ -n "$old_name" && "$old_name" != "$keep_name" && -d "$DIR/versions/$old_name" ]]; then previous="$old_name"; fi
  if [[ -z "$previous" ]]; then
    for n in "$DIR/versions"/*; do
      [[ -d "$n" ]] || continue
      n="${n##*/}"
      [[ "$n" != "$keep_name" ]] || continue
      v="$(folder_version "$n")"
      [[ -n "$v" && "$v" != "$keep_ver" ]] || continue
      if [[ -z "$previous_ver" || "$(ver_cmp "$v" "$previous_ver")" -gt 0 ]]; then
        previous="$n" previous_ver="$v"
      fi
    done
  fi
  for n in "$DIR/versions"/*; do
    [[ -d "$n" ]] || continue
    n="${n##*/}"
    [[ "$n" != "$keep_name" && "$n" != "$previous" ]] || continue
    if version_in_use "$n"; then continue; fi
    /bin/rm -rf "${DIR:?}/versions/${n:?}"
  done
}

# Unpacks the release ($1) into BUILD_DIR and checks that it holds package.json, server.mjs and the launcher.
# $2 = tar's --strip-components count.
unpack_release() {
  /usr/bin/tar -xzf "$1" -C "$BUILD_DIR" --strip-components="$2" || return 1
  [[ -f "$BUILD_DIR/package.json" && -f "$BUILD_DIR/server.mjs" && -f "$BUILD_DIR/bin/$LAUNCHER_NAME" ]] || return 1
  /bin/chmod 755 "$BUILD_DIR/bin/$LAUNCHER_NAME"
}

# Installs the release: builds versions/<name>, writes .installed-release (0600), atomically swaps current,
# writes installed.version, ensures DATA_DIR (0700), and prunes old versions. $1 = tarball, $2 = strip, $3 = version.
install_release() {
  local tarball="$1" strip="$2" version="$3" versions="$DIR/versions" name old_name="" created=no iv_tmp
  if [[ ! -d "$DIR" ]]; then
    /bin/mkdir -p "$DIR" && /bin/chmod 700 "$DIR" || die "Couldn't create $DIR"
    created=yes
  fi
  take_lock
  if [[ ! -e "$DIR/$MARKER_NAME" ]]; then printf 'created=%s\n' "$created" >"$DIR/$MARKER_NAME" || die "Couldn't write in $DIR"; fi
  /bin/mkdir -p "$versions" || die "Couldn't create $versions"
  if [[ -L "$DIR/current" ]]; then old_name="$(basename "$(/usr/bin/readlink "$DIR/current")")"; fi
  name="$version"
  if [[ -e "$versions/$name" || -L "$versions/$name" ]]; then name="$version.r-$(rand_suffix)"; fi
  BUILD_DIR="$versions/$name"
  /bin/mkdir "$BUILD_DIR" || {
    BUILD_DIR=""
    die "Couldn't create $versions/$name"
  }
  print_step "Unpacking $APP_NAME $version..."
  if ! unpack_release "$tarball" "$strip"; then
    /bin/rm -rf "$BUILD_DIR"
    BUILD_DIR=""
    die "The release couldn't be unpacked, so nothing was changed"
  fi
  # Mark this tree as an installed release (distinguishing it from a git checkout for lib/updates.mjs) before swap.
  if ! printf '%s\n' "$version" >"$BUILD_DIR/$RELEASE_MARKER" || ! /bin/chmod 600 "$BUILD_DIR/$RELEASE_MARKER"; then
    /bin/rm -rf "$BUILD_DIR"
    BUILD_DIR=""
    die "Couldn't write $RELEASE_MARKER in $BUILD_DIR, so nothing was changed"
  fi
  if [[ -d "$DIR/current.new" && ! -L "$DIR/current.new" ]]; then /bin/rm -rf "$DIR/current.new"; fi
  /bin/rm -f "$DIR/current.new"
  /bin/ln -s "versions/$name" "$DIR/current.new" && /bin/mv -fh "$DIR/current.new" "$DIR/current" ||
    die "Couldn't switch $DIR/current to versions/$name; the existing install was left as it was"
  BUILD_DIR=""
  iv_tmp="$DIR/.installed.version.tmp.$$"
  if ! printf '%s\n' "$version" >"$iv_tmp" || ! /bin/chmod 644 "$iv_tmp" || ! /bin/mv -f "$iv_tmp" "$DIR/installed.version"; then
    /bin/rm -f "$iv_tmp"
    die "Couldn't write $DIR/installed.version"
  fi
  # Ensure data folder exists with owner-only 0700 permissions (guarded against symlinks in check_entry_root).
  if [[ -L "$DATA_DIR" ]]; then
    die "$DATA_DIR is a symbolic link; refusing to set permissions"
  fi
  if ! /bin/mkdir -p "$DATA_DIR" || ! /bin/chmod 700 "$DATA_DIR"; then
    die "Couldn't create or secure data folder $DATA_DIR"
  fi
  prune_versions "$name" "$version" "$old_name"
}

# ---- Apps & command formatting ----

claude_running() { pgrep -x Claude >/dev/null 2>&1; }

find_apps() {
  local alt_claude="${HOME%/}/Applications/${CLAUDE_APP##*/}"
  local alt_tldraw="${HOME%/}/Applications/${TLDRAW_APP##*/}"
  if [[ ! -d "$CLAUDE_APP" && -d "$alt_claude" ]]; then CLAUDE_APP="$alt_claude"; fi
  if [[ ! -d "$TLDRAW_APP" && -d "$alt_tldraw" ]]; then TLDRAW_APP="$alt_tldraw"; fi
}

bundle_version() { /usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist" 2>/dev/null || true; }

# This installer's own command, for messages: site, --dir/--data-dir if custom, and the given flags ($@).
install_cmd() {
  local q_base q_dir q_data flags="" f
  printf -v q_base '%q' "$BASE"
  for f in "$@"; do flags="$flags $f"; done
  if [[ -n "$CUSTOM_DATA_DIR" || -n "$DATA_DIR_ARG" ]]; then
    printf -v q_data '%q' "$DATA_DIR"
    flags=" --data-dir $q_data$flags"
  fi
  if [[ -n "$DIR_ARG" || -n "${TLDRAW_HOME:-}" ]]; then
    printf -v q_dir '%q' "$DIR"
    flags=" --dir $q_dir$flags"
  fi
  if [[ -n "$flags" ]]; then
    printf '%s\n' "curl -fsSL $q_base/install.sh | bash -s --$flags"
  else
    printf '%s\n' "curl -fsSL $q_base/install.sh | bash"
  fi
}

q_launcher() {
  local q
  printf -v q '%q' "$LAUNCHER"
  printf '%s\n' "$q"
}

print_next_steps() {
  echo ""
  echo "Next steps:"
  echo "  1. If Claude Desktop was already open, quit it (⌘Q) and reopen it. Keep tldraw office open whenever you use the tools."
  echo "  2. Start a new chat in Claude Desktop and ask Claude to inspect or draw on your open board."
  echo "  3. Ask Claude to open tldraw_settings to change listed tools, read-only mode, timeouts or update checks."
  echo "  Check any time with: $(install_cmd --status)"
}

print_dry_run() {
  local action="$1" installed="$2" latest="$3" need_bun="$4" how="$5" desktop="$6" add_entry="$7" replace_other="$8"
  local update_data_dir="$9" other_cmd="${10}" drop_names="${11}" go_flags=()
  echo ""
  echo "Dry run: nothing was changed. A real run would:"
  case "$action" in
    install) echo "  - install $APP_NAME $latest in $DIR" ;;
    repair) echo "  - repair $APP_NAME $installed in $DIR (build a fresh copy beside it, then switch)" ;;
    update) echo "  - update $APP_NAME from $installed to $latest in $DIR" ;;
    *) echo "  - install $APP_NAME $latest in $DIR, in place of $installed (--allow-downgrade)" ;;
  esac
  echo "  - ensure data folder $DATA_DIR exists (mode 0700)"
  if [[ "$need_bun" == true ]]; then
    echo "  - install Bun $BUN_VERSION $how (only with --install-bun)"
  fi
  if [[ "$desktop" != true ]]; then
    echo "  - skip the $ENTRY_NAME entry: Claude Desktop wasn't found"
  elif [[ "$replace_other" == true ]]; then
    echo "  - replace another server's $ENTRY_NAME entry (it runs: ${other_cmd:-(unknown)}) with $APP_NAME in $CFG_PATH, after a backup"
    [[ -z "$drop_names" ]] || echo "    Replacing it drops non-TLDRAW_* env vars: $drop_names (names only); TLDRAW_* vars are kept."
    echo "    This needs --replace-entry in addition to --yes."
  elif [[ "$update_data_dir" == true ]]; then
    echo "  - add TLDRAW_MCP_DATA_DIR=$DATA_DIR to the $ENTRY_NAME entry in $CFG_PATH, after a backup"
  elif [[ "$add_entry" == true ]]; then
    echo "  - add the $ENTRY_NAME entry to $CFG_PATH, after a backup"
  else
    echo "  - leave the $ENTRY_NAME entry in $CFG_PATH as it is (it already runs this install)"
  fi
  echo "  - open Claude Desktop if it isn't running (never quit it)"
  go_flags=(--no-input --yes)
  if [[ "$need_bun" == true ]]; then go_flags+=(--install-bun); fi
  if [[ "$replace_other" == true ]]; then go_flags+=(--replace-entry); fi
  if [[ "$action" == downgrade ]]; then go_flags+=(--allow-downgrade); fi
  echo "To go ahead, with the owner's go-ahead: $(install_cmd "${go_flags[@]}")"
}

# Checks whether an existing "ours" entry in CFG_REAL conflicts with our target DATA_DIR.
# Prints an error message via die if it conflicts. Prints "update_needed" if ours has no custom dir and CUSTOM_DATA_DIR is set.
check_data_dir_conflict() {
  local raw existing norm_existing canon_existing canon_target
  [[ "$CFG_STATE" == ours ]] || return 0
  raw="$(entry_config data-dir "$CFG_REAL" "$LAUNCHER")"
  case "$raw" in
    unset | error | invalid) return 0 ;;
    set:*) existing="${raw#set:}" ;;
    *) return 0 ;;
  esac
  norm_existing="$(normalise_data_dir "$existing")"
  if [[ -z "$norm_existing" ]]; then
    die "Claude Desktop's $ENTRY_NAME entry has an invalid TLDRAW_MCP_DATA_DIR ($existing), so nothing was changed. Fix or remove TLDRAW_MCP_DATA_DIR in $CFG_PATH, then run this again"
  fi
  canon_existing="$(lowercase "$(canonical_path "$norm_existing" 2>/dev/null || printf '%s' "$norm_existing")")"
  canon_target="$(lowercase "$(canonical_path "$DATA_DIR" 2>/dev/null || printf '%s' "$DATA_DIR")")"
  if [[ "$canon_existing" != "$canon_target" ]]; then
    die "Claude Desktop's $ENTRY_NAME entry keeps its data in $existing, but this run would use $DATA_DIR. Nothing was changed. Run this again with --data-dir $(printf '%q' "$existing") (or update TLDRAW_MCP_DATA_DIR in $CFG_PATH)"
  fi
}

# ---- Install ----

do_install() {
  local tool bun="" bun_v="" bun_dir="" need_bun=false app_version="" tldraw_ver="" desktop=false latest installed cmp action
  local replace_other=false add_entry=false update_data_dir=false cfg_inspect="" other_cmd="" drop_names="" line how="" question entry_q
  local was_running=false locked
  print_step "Installing $APP_NAME ($APP_TITLE)"
  # 1. Check platform, tools, site, apps.
  [[ "$(uname -s)" == Darwin ]] || die "This installer is for macOS"
  for tool in curl /usr/bin/awk osascript open /usr/bin/shasum /usr/bin/unzip /usr/bin/plutil pgrep; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool isn't available"
  done
  [[ -n "$BASE" ]] || die "There is no site to install from, so nothing was changed"
  ensure_tmp
  latest="$(fetch_latest_version "$BASE" "$TMP_DIR/latest.version")"
  [[ -n "$latest" ]] || die "Couldn't read a version (X.Y.Z) from $BASE/$RELEASE_VERSION_FILE, so nothing was changed"
  if [[ -d "$CLAUDE_APP" ]]; then
    desktop=true
    app_version="$(bundle_version "$CLAUDE_APP")"
    print_success "macOS and Claude Desktop ${app_version:-found}"
  elif [[ -d "$(dirname "$CFG_PATH_DEFAULT")" ]]; then
    desktop=true
    print_success "macOS and Claude Desktop (its config folder is there; the app wasn't found at $CLAUDE_APP)"
  else
    print_warning "Claude Desktop isn't at $CLAUDE_APP. The server will be installed, but the $ENTRY_NAME entry will be skipped."
  fi
  if [[ -d "$TLDRAW_APP" ]]; then
    tldraw_ver="$(bundle_version "$TLDRAW_APP")"
    print_success "tldraw office ${tldraw_ver:-found}"
  else
    print_warning "tldraw office isn't at $TLDRAW_APP. Install it and keep it open when using Claude."
  fi

  # 2. Check folders and compare versions.
  check_folder
  check_entry_root
  installed="$(installed_version)"
  action=install
  if [[ -n "$installed" ]]; then
    cmp="$(ver_cmp "$latest" "$installed")"
    if [[ "$cmp" == 0 ]]; then
      action=repair
      print_step "$APP_NAME $installed is already installed; this repairs it."
    elif [[ "$cmp" == -1 ]]; then
      if [[ "$ALLOW_DOWNGRADE" != true ]]; then
        die "$APP_NAME $installed is installed and the site has the older $latest, so nothing was changed. To go back anyway, with the owner's go-ahead, add --allow-downgrade"
      fi
      action=downgrade
      print_warning "Going back from $installed to $latest (--allow-downgrade)."
    else
      action=update
      print_step "Updating $APP_NAME from $installed to $latest."
    fi
  fi

  # 3. Inspect Claude Desktop's config & check custom data folder conflict BEFORE touching Bun, files, or config.
  resolve_config
  if [[ "$desktop" == true ]]; then
    case "$CFG_STATE" in
      invalid | unreadable | encoding | link)
        die "$(config_problem "$CFG_STATE") ($CFG_PATH), so nothing was changed. Fix it, then run this again"
        ;;
      none | missing | other | ours)
        check_data_dir_conflict
        if [[ "$CFG_STATE" == ours && -n "$CUSTOM_DATA_DIR" && "$(entry_config data-dir "$CFG_REAL" "$LAUNCHER")" == unset ]]; then
          add_entry=true
          update_data_dir=true
        fi
        if [[ "$CFG_STATE" != ours || "$update_data_dir" == true ]]; then
          locked="$(config_locked_reason "$CFG_REAL")"
          if [[ -n "$locked" ]]; then
            die "Claude Desktop's config ($CFG_PATH) can't be changed: $locked. Nothing was changed. Change that yourself (for example chmod u+w, or chflags nouchg), then run this again"
          fi
        fi
        ;;
    esac
    case "$CFG_STATE" in
      none | missing) add_entry=true ;;
      other)
        add_entry=true
        replace_other=true
        cfg_inspect="$(entry_config inspect "$CFG_REAL" "$LAUNCHER")"
        while IFS= read -r line; do
          case "$line" in
            command=*) other_cmd="${line#command=}" ;;
            drop=*) drop_names="${drop_names:+$drop_names, }${line#drop=}" ;;
          esac
        done <<<"$cfg_inspect"
        ;;
    esac
  fi

  # 4. Find Bun (only checked here; never installed until step 7 after download verification).
  bun="$(find_bun)"
  if [[ -z "$bun" ]]; then
    how="$(bun_install_how)"
    print_warning "Bun isn't installed, and $ENTRY_NAME runs with it."
    need_bun=true
  else
    bun_v="$(bun_version "$bun")"
    if ! version_at_least "${bun_v:-0}" "$BUN_MIN"; then
      die "Bun ${bun_v:-unknown} at $bun is older than $BUN_MIN, which $ENTRY_NAME needs. Nothing was changed. Update it (brew upgrade bun, or $bun upgrade), then run this again"
    fi
    bun_dir="$(dirname "$bun")"
    print_success "Bun $bun_v: $bun"
  fi

  # 5. Questions: all of them, before any change or download. A dry run asks nothing.
  if [[ "$DRY_RUN" != true ]]; then
    if [[ "$YES" != true ]]; then
      if [[ "$HAVE_TTY" != true ]]; then
        if [[ "$need_bun" == true ]]; then
          die "Nothing was changed: there is no terminal to ask on. With the owner's go-ahead, run again with --yes --install-bun (installs Bun $how)"
        fi
        die "Nothing was changed: there is no terminal to ask on. With the owner's go-ahead, run again with --yes"
      fi
      case "$action" in
        install) question="Install $APP_NAME $latest in $DIR?" ;;
        repair) question="Repair $APP_NAME $latest in $DIR?" ;;
        update) question="Update $APP_NAME from $installed to $latest in $DIR?" ;;
        *) question="Install $APP_NAME $latest in $DIR, in place of $installed?" ;;
      esac
      ask_yes_no "$question" || die "Nothing was changed."
    fi
    if [[ "$need_bun" == true && "$INSTALL_BUN_OK" != true ]]; then
      if [[ "$HAVE_TTY" == true ]] && ask_yes_no "Install Bun now, $how?"; then
        INSTALL_BUN_OK=true
      elif [[ "$HAVE_TTY" == true ]]; then
        die "Bun wasn't installed, so nothing was changed. Install it yourself (brew install bun, or see https://bun.sh), then run this again"
      else
        die "Nothing was changed. With the owner's go-ahead, run this again with --install-bun to install Bun $how; or install it yourself (brew install bun)"
      fi
    fi
    if [[ "$add_entry" == true ]]; then
      if [[ "$replace_other" == true ]]; then
        echo "Claude Desktop already has an entry named '$ENTRY_NAME' that runs something else: ${other_cmd:-(unknown)}"
        [[ -z "$drop_names" ]] || echo "Replacing it drops non-TLDRAW_* env vars: $drop_names (names only). A backup of the config keeps them."
        if [[ "$YES" == true && "$REPLACE_ENTRY" != true ]]; then
          die "Nothing was changed: --yes doesn't replace another server's entry. With the owner's go-ahead, add --replace-entry to replace it"
        fi
        entry_q="Replace it with $APP_NAME ($CFG_PATH; a backup is kept)?"
      elif [[ "$update_data_dir" == true ]]; then
        entry_q="Add TLDRAW_MCP_DATA_DIR=$DATA_DIR to the $ENTRY_NAME entry in Claude Desktop's config ($CFG_PATH; a backup is kept)?"
      else
        entry_q="Add the $ENTRY_NAME entry to Claude Desktop's config ($CFG_PATH; a backup is kept)?"
      fi
      if [[ "$YES" == true ]] || ask_yes_no "$entry_q"; then :; else
        add_entry=false
        print_warning "The $ENTRY_NAME entry won't be added. The server will still be installed."
      fi
    fi
  fi

  # 6. Download and check, into a temporary folder.
  print_step "Downloading $APP_NAME $latest..."
  curl_get "$BASE/$RELEASE_FILE" "$TMP_DIR/$RELEASE_FILE" 300 || die "Download failed: $BASE/$RELEASE_FILE. Nothing was changed"
  curl_get "$BASE/$RELEASE_SHA_FILE" "$TMP_DIR/$RELEASE_SHA_FILE" 300 || die "Download failed: $BASE/$RELEASE_SHA_FILE. Nothing was changed"
  local expected actual
  expected="$(/usr/bin/awk 'NR == 1 { print tolower($1) }' "$TMP_DIR/$RELEASE_SHA_FILE")"
  actual="$(sha256_of "$TMP_DIR/$RELEASE_FILE")"
  if [[ ! "$expected" =~ ^[0-9a-f]{64}$ || "$expected" != "$actual" ]]; then
    print_error "Checksum mismatch — nothing was changed."
    print_error "Expected: ${expected:-<none>}"
    print_error "Got:      $actual"
    print_error "A new release can take about 10 minutes to reach everyone; wait and run the installer again."
    exit 1
  fi
  local members pkgfile lead strip=0 listing tar_version
  listing="$(/usr/bin/tar -tvzf "$TMP_DIR/$RELEASE_FILE" 2>/dev/null)" || die "The download isn't a readable archive. Nothing was changed"
  if /usr/bin/grep -q '^[^-d]' <<<"$listing"; then die "The download holds links or special files, which this installer refuses. Nothing was changed"; fi
  members="$(/usr/bin/tar -tzf "$TMP_DIR/$RELEASE_FILE" 2>/dev/null)" || die "The download isn't a readable archive. Nothing was changed"
  if /usr/bin/grep -q -E '(^/|(^|/)\.\.(/|$))' <<<"$members"; then die "The download holds unsafe paths. Nothing was changed"; fi
  pkgfile="$(/usr/bin/grep -E -m 1 '^(\./)?([^/]+/)?package\.json$' <<<"$members" || true)"
  [[ -n "$pkgfile" ]] || die "The download doesn't look like $APP_NAME (no package.json). Nothing was changed"
  lead="${pkgfile%package.json}"
  if [[ "$lead" != "" && "$lead" != "./" ]]; then
    strip="$(printf '%s' "$lead" | /usr/bin/tr -cd '/' | /usr/bin/wc -c | /usr/bin/tr -d ' ')"
  fi
  /usr/bin/grep -qxF "${lead}server.mjs" <<<"$members" || die "The download doesn't look like $APP_NAME (no server.mjs). Nothing was changed"
  /usr/bin/grep -qxF "${lead}bin/$LAUNCHER_NAME" <<<"$members" || die "The download doesn't look like $APP_NAME (no bin/$LAUNCHER_NAME). Nothing was changed"
  /usr/bin/tar -xzf "$TMP_DIR/$RELEASE_FILE" -O "$pkgfile" >"$TMP_DIR/package.json" 2>/dev/null || die "Couldn't read the download's package.json. Nothing was changed"
  tar_version="$(pkg_version "$TMP_DIR/package.json")"
  if [[ "$tar_version" != "$latest" ]]; then
    die "The download's version (${tar_version:-unknown}) doesn't match $RELEASE_VERSION_FILE ($latest). Nothing was changed"
  fi
  print_success "Downloaded $APP_NAME $latest; its SHA-256 matches the site's checksum"
  if [[ "$DRY_RUN" == true ]]; then
    print_dry_run "$action" "$installed" "$latest" "$need_bun" "$how" "$desktop" "$add_entry" "$replace_other" "$update_data_dir" "$other_cmd" "$drop_names"
    return 0
  fi

  # 7. Bun, now that the download is verified.
  if [[ "$need_bun" == true ]]; then
    install_bun || die "Bun wasn't installed, so nothing else was changed. Install Bun yourself (see https://bun.sh), then run this again"
    bun="$(find_bun)"
    if [[ -z "$bun" && -x "${HOME%/}/.bun/bin/bun" ]]; then bun="${HOME%/}/.bun/bin/bun"; fi
    [[ -n "$bun" ]] || die "Bun was installed, but the installer can't find it (looked in PATH, /opt/homebrew/bin, /usr/local/bin and ~/.bun/bin)"
    bun_v="$(bun_version "$bun")"
    version_at_least "${bun_v:-0}" "$BUN_MIN" || die "The Bun at $bun ($bun_v) is older than $BUN_MIN"
    bun_dir="$(dirname "$bun")"
    print_success "Bun $bun_v: $bun"
  fi

  # 8. Install release and secure data folder.
  install_release "$TMP_DIR/$RELEASE_FILE" "$strip" "$latest"
  print_success "Installed $APP_NAME $latest in $DIR"

  # 9. Claude Desktop's entry.
  local backup
  if [[ "$add_entry" == true ]]; then
    if backup="$(write_config add "$bun_dir" "$CUSTOM_DATA_DIR")"; then
      if [[ "$replace_other" == true ]]; then
        print_success "Replaced the $ENTRY_NAME entry in $CFG_PATH${backup:+ (backup: $backup)}"
        [[ -z "$drop_names" ]] || print_warning "The replaced entry's non-TLDRAW_* env held: $drop_names (names only). They are gone from the config; the backup still has them."
      elif [[ "$update_data_dir" == true ]]; then
        print_success "Added TLDRAW_MCP_DATA_DIR to the $ENTRY_NAME entry in $CFG_PATH${backup:+ (backup: $backup)}"
      else
        print_success "Added the $ENTRY_NAME entry to $CFG_PATH${backup:+ (backup: $backup)}"
      fi
    else
      print_error "The $ENTRY_NAME entry wasn't added; $APP_NAME $latest is installed."
      print_entry_by_hand "$bun_dir" "$CUSTOM_DATA_DIR"
      exit 1
    fi
  elif [[ "$desktop" != true ]]; then
    print_entry_by_hand "$bun_dir" "$CUSTOM_DATA_DIR"
  elif [[ "$CFG_STATE" == ours ]]; then
    print_success "The $ENTRY_NAME entry in $CFG_PATH already runs this install; it was left as it is"
  else
    print_entry_by_hand "$bun_dir" "$CUSTOM_DATA_DIR"
  fi
  release_lock

  # 10. Claude Desktop: open it if it isn't running. Never quit it.
  if [[ "$desktop" == true ]]; then
    if claude_running; then
      was_running=true
    elif [[ ! -d "$CLAUDE_APP" ]]; then
      :
    elif [[ "$NO_OPEN_FLAG" == true ]] || [[ -n "${TLDRAW_INSTALL_NO_OPEN:-}" && "${TLDRAW_INSTALL_NO_OPEN:-}" != 0 ]]; then
      echo "Not opening Claude Desktop (--no-open)."
    elif open "$CLAUDE_APP" >/dev/null 2>&1; then
      echo "Opened Claude Desktop."
    else
      print_warning "Couldn't open Claude Desktop; open it yourself."
    fi
  fi
  if [[ "$was_running" == true ]]; then echo "Claude Desktop is open: quit it (⌘Q) and reopen it."; fi

  # 11. Next steps.
  print_next_steps
}

# ---- --status & Desktop log parsing ----

# What Claude Desktop's log for the entry says about its server, from its last start on:
#   "<none|starting|running|stopped|failed> <UTC time> <error text, for failed>"
# Uses grep || true so a log without "Initializing server..." never fails under set -euo pipefail.
server_state() {
  local from
  [[ -f "$1" && -r "$1" ]] || {
    echo none
    return 0
  }
  from="$({ LC_ALL=C /usr/bin/grep -a -n -E '^[0-9TZ:.-]+ \[[^]]*\] \[info\] Initializing server\.\.\.' "$1" 2>/dev/null || true; } | /usr/bin/tail -n 1 | /usr/bin/cut -d: -f1)"
  [[ -n "$from" ]] || {
    echo none
    return 0
  }
  # Only Claude Desktop's own words count: "<time> [<entry>] [<level>] <text>", matched at the start of <text>.
  /usr/bin/tail -n "+$from" "$1" | LC_ALL=C /usr/bin/tr -d '\000' | LC_ALL=C /usr/bin/awk '
    function sanitize(s) {
      gsub(/\033\[[0-9;?]*[ -\/]*[@-~]/, "", s)
      gsub(/\033\][^\007\033]*(\007|\033\\)/, "", s)
      gsub(/\033./, "", s)
      gsub(/[\001-\037\177]/, "?", s)
      return s
    }
    match($0, /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]*Z \[[^]]*\] \[[a-z]+\] /) {
      ts = substr($0, 1, index($0, " ") - 2)
      text = substr($0, RLENGTH + 1)
      level = $0
      sub(/^[^]]*\] \[/, "", level)
      sub(/\].*$/, "", level)
      if (level == "info" && index(text, "Initializing server...") == 1) { state = "starting"; since = ts; err = ""; next }
      if (state == "") next
      if (index(text, "Server transport closed unexpectedly") == 1) { state = "failed"; since = ts; next }
      if (level == "error") {
        if (err == "") err = substr(sanitize(text), 1, 140)
        if (index(text, "Server disconnected") == 1) { state = "failed"; since = ts }
        next
      }
      if (state == "failed") next
      if (index(text, "Server disconnected") == 1) { state = "failed"; since = ts; next }
      if (index(text, "Server transport closed") == 1) { state = "stopped"; since = ts; next }
      if (state == "starting" && (index(text, "Server started and connected") == 1 || index(text, "Message from server:") == 1)) { state = "running"; since = ts }
    }
    END { if (state == "") print "none"; else print state, since, err }'
}

# A UTC time from the log ("2026-10-15T13:58:54.739") as local time: "14:58" today, "15 Oct 14:58" otherwise.
local_time() {
  local epoch
  epoch="$(/bin/date -j -u -f '%Y-%m-%dT%H:%M:%S' "${1%%.*}" '+%s' 2>/dev/null)" || {
    printf '%s UTC\n' "${1%%.*}"
    return 0
  }
  if [[ "$(/bin/date -r "$epoch" '+%Y-%m-%d')" == "$(/bin/date '+%Y-%m-%d')" ]]; then
    /bin/date -r "$epoch" '+%H:%M'
  else
    /bin/date -r "$epoch" '+%e %b %H:%M' | /usr/bin/sed 's/^ //'
  fi
}

# When a file or link last changed, as a UTC time like the log's (2026-11-24T09:00:00), or nothing.
changed_at() {
  local epoch
  epoch="$(/usr/bin/stat -f '%m' "$1" 2>/dev/null)" || return 0
  /bin/date -u -r "$epoch" '+%Y-%m-%dT%H:%M:%S'
}

do_status() {
  local installed latest="" latest_text bun bun_v="" bun_text bun_ok=false
  local tldraw_ver="" tldraw_text app_version="" desktop_text entry_text
  local log_file e_srv="" e_since="" e_err="" switched="" stale=false running=false server_text
  local install_broken=false n=0 line next="" ready=no
  ensure_tmp
  installed="$(installed_version)"
  [[ -e "$DIR/$MARKER_NAME" ]] || installed=""
  if [[ -n "$installed" && (! -x "$LAUNCHER" || ! -f "$DIR/current/server.mjs" || ! -f "$DIR/current/$RELEASE_MARKER") ]]; then
    install_broken=true
  fi
  echo "Install folder: $DIR"
  echo "Installed: ${installed:-none}"
  if [[ -z "$BASE" ]]; then
    latest_text="none (no site)"
  else
    latest="$(fetch_latest_version "$BASE" "$TMP_DIR/latest.version")"
    if [[ -z "$latest" ]]; then
      latest_text="unknown (couldn't check)"
    elif [[ -z "$installed" || "$(ver_cmp "$latest" "$installed")" -gt 0 ]]; then
      latest_text="$latest (update available)"
    else
      latest_text="$latest (up to date)"
    fi
  fi
  echo "Latest: $latest_text"
  echo "Launcher: $LAUNCHER"
  bun="$(find_bun)"
  if [[ -z "$bun" ]]; then
    bun_text="not installed"
  else
    bun_v="$(bun_version "$bun")"
    if version_at_least "${bun_v:-0}" "$BUN_MIN"; then
      bun_ok=true
      bun_text="$bun (${bun_v:-unknown})"
    else
      bun_text="$bun (${bun_v:-unknown}; needs $BUN_MIN or later)"
    fi
  fi
  echo "Bun: $bun_text"
  if [[ -d "$TLDRAW_APP" ]]; then
    tldraw_ver="$(bundle_version "$TLDRAW_APP")"
    tldraw_text="${tldraw_ver:-installed}"
  else
    tldraw_text="not installed"
  fi
  echo "tldraw office: $tldraw_text"

  resolve_config
  if [[ -d "$CLAUDE_APP" ]]; then
    app_version="$(bundle_version "$CLAUDE_APP")"
    desktop_text="${app_version:-installed}"
  elif [[ -d "$(dirname "$CFG_PATH_DEFAULT")" ]]; then
    desktop_text="installed"
  else
    desktop_text="not installed"
  fi
  if claude_running; then running=true; fi
  case "$CFG_STATE" in
    ours | other | none) entry_text="entry '$ENTRY_NAME' $CFG_STATE" ;;
    missing) entry_text="config missing" ;;
    invalid) entry_text="config invalid" ;;
    encoding) entry_text="config not UTF-8" ;;
    *) entry_text="config unreadable" ;;
  esac
  echo "Claude Desktop: $desktop_text; $entry_text  ($CFG_PATH)"

  log_file="$LOG_DIR/mcp-server-$ENTRY_NAME.log"
  read -r e_srv e_since e_err <<<"$(server_state "$log_file")"
  if [[ -L "$DIR/current" ]]; then switched="$(changed_at "$DIR/current")"; fi
  if [[ "$e_srv" == running && -n "$switched" && "$e_since" < "$switched" ]]; then stale=true; fi
  if [[ "$running" != true ]]; then
    server_text="Claude Desktop isn't running"
  elif [[ "$stale" == true ]]; then
    server_text="stale (installed ${installed:-?} is newer; quit and reopen Claude Desktop)"
  else
    case "$e_srv" in
      running) server_text="running since $(local_time "$e_since")" ;;
      starting) server_text="starting since $(local_time "$e_since")" ;;
      stopped) server_text="stopped at $(local_time "$e_since")" ;;
      failed) server_text="failed at $(local_time "$e_since")${e_err:+: $e_err}" ;;
      *) server_text="hasn't started" ;;
    esac
  fi
  echo "Entry server: $server_text"

  if [[ "$CFG_STATE" != link ]]; then
    while IFS= read -r line; do
      [[ -n "$line" ]] && n=$((n + 1))
    done <<<"$(list_backups "$CFG_REAL")"
  fi
  echo "Config backups: $n"

  if [[ -z "$bun" ]]; then
    next="install Bun $BUN_MIN or later (ask first): $(install_cmd --install-bun)"
  elif [[ "$bun_ok" != true ]]; then
    next="update Bun to $BUN_MIN or later (brew upgrade bun, or $bun upgrade)"
  elif [[ -z "$installed" || "$install_broken" == true ]]; then
    next="run the install command: $(install_cmd)"
  elif [[ "$CFG_STATE" == invalid || "$CFG_STATE" == unreadable || "$CFG_STATE" == encoding || "$CFG_STATE" == link ]]; then
    next="$(config_problem "$CFG_STATE") ($CFG_PATH): fix it, then check again."
  elif [[ "$desktop_text" == "not installed" ]]; then
    next="install Claude Desktop (https://claude.ai/download), or in Claude Code run: claude mcp add --scope user $ENTRY_NAME -- $(q_launcher)"
  elif [[ "$CFG_STATE" == other ]]; then
    next="replace the existing $ENTRY_NAME entry in Claude Desktop's config (ask first): $(install_cmd --replace-entry)"
  elif [[ "$CFG_STATE" != ours ]]; then
    next="add the $ENTRY_NAME entry to Claude Desktop's config: $(install_cmd)"
  elif [[ "$tldraw_text" == "not installed" ]]; then
    next="install tldraw office and keep it open when using Claude"
  elif [[ "$running" != true ]]; then
    next="open Claude Desktop"
  elif [[ "$e_srv" == failed ]]; then
    next="quit Claude Desktop (⌘Q) and reopen it; if it still fails, see $log_file"
  elif [[ "$stale" == true ]]; then
    next="quit Claude Desktop (⌘Q) and reopen it, so it starts release $installed"
  elif [[ "$e_srv" == none || "$e_srv" == stopped ]]; then
    next="quit Claude Desktop (⌘Q) and reopen it, so it starts the $ENTRY_NAME entry"
  elif [[ "$e_srv" == starting ]]; then
    next="wait a minute and check again: Claude Desktop is starting the $ENTRY_NAME entry"
  fi
  if [[ -z "$next" ]]; then ready=yes; fi
  echo "Ready: $ready"
  echo "Next: ${next:-nothing}"
}

# ---- --uninstall ----

uninstall_entry_only() {
  local backup locked
  if [[ "$CFG_STATE" != ours ]]; then die "Nothing to remove: $DIR doesn't exist"; fi
  echo "$DIR doesn't exist, but Claude Desktop's config still has the $ENTRY_NAME entry that ran it."
  if [[ "$YES" != true ]]; then
    ask_yes_no "Remove just that entry from $CFG_PATH (a backup is kept)?" ||
      die "Not removed$([[ "$HAVE_TTY" == true ]] || echo " (with no terminal, add --yes)")."
  fi
  locked="$(config_locked_reason "$CFG_REAL")"
  [[ -z "$locked" ]] || die "Claude Desktop's config ($CFG_PATH) can't be changed: $locked. Nothing was changed"
  backup="$(write_config remove)" || die "Couldn't remove the $ENTRY_NAME entry, so nothing was changed"
  print_success "Removed the $ENTRY_NAME entry from $CFG_PATH${backup:+ (backup: $backup)}"
}

do_uninstall() {
  local backup remaining=0 locked left item created=yes
  resolve_config
  case "$CFG_STATE" in
    invalid | unreadable | encoding | link)
      die "$(config_problem "$CFG_STATE") ($CFG_PATH), so nothing was changed. Fix it, or remove the $ENTRY_NAME entry by hand, then run this again"
      ;;
  esac
  if [[ ! -d "$DIR" ]]; then
    uninstall_entry_only
    return 0
  fi
  [[ -e "$DIR/$MARKER_NAME" ]] || die "$DIR isn't a $APP_NAME install folder; leaving it alone"
  if [[ "$CFG_STATE" == ours ]]; then
    locked="$(config_locked_reason "$CFG_REAL")"
    [[ -z "$locked" ]] || die "Claude Desktop's config ($CFG_PATH) can't be changed: $locked. Nothing was changed"
  fi
  if [[ "$YES" != true ]]; then
    if claude_running; then
      echo "Claude Desktop is open. Quit it (⌘Q) before you go on."
    fi
    ask_yes_no "Remove $APP_NAME (what it installed in $DIR) and the $ENTRY_NAME entry from Claude Desktop's config?" ||
      die "Not removed$([[ "$HAVE_TTY" == true ]] || echo " (with no terminal, add --yes)")."
  elif claude_running; then
    print_warning "Claude Desktop is open. Quit it (⌘Q) so it stops running $APP_NAME."
  fi
  take_lock
  if [[ "$CFG_STATE" == ours ]]; then
    backup="$(write_config remove)" || die "Couldn't remove the $ENTRY_NAME entry, so nothing else was removed"
    print_success "Removed the $ENTRY_NAME entry from $CFG_PATH${backup:+ (backup: $backup)}"
  elif [[ "$CFG_STATE" == other ]]; then
    print_warning "The $ENTRY_NAME entry in $CFG_PATH runs something else, so it was left alone."
  fi
  # Remove only what the installer made in $DIR. Never delete user files or the data folder.
  /bin/rm -f "$DIR/current" "$DIR/installed.version"
  if [[ -d "$DIR/current.new" && ! -L "$DIR/current.new" ]]; then /bin/rm -rf "$DIR/current.new"; else /bin/rm -f "$DIR/current.new"; fi
  if [[ -L "$DIR/versions" ]]; then
    print_warning "$DIR/versions is a link; it was left alone."
  else
    /bin/rm -rf "${DIR:?}/versions"
  fi
  /usr/bin/grep -q 'created=no' "$DIR/$MARKER_NAME" 2>/dev/null && created=no
  /bin/rm -f "$DIR/$MARKER_NAME" "$DIR/.DS_Store"
  release_lock
  left="$(/usr/bin/find "$DIR" -mindepth 1 -maxdepth 1 2>/dev/null || true)"
  if [[ -z "$left" && "$created" == yes ]]; then
    /bin/rmdir "$DIR" 2>/dev/null || true
    print_success "Removed $DIR"
  elif [[ -z "$left" ]]; then
    print_success "Removed what $APP_NAME installed in $DIR (the folder was there before, so it was kept)"
  else
    print_success "Removed what $APP_NAME installed in $DIR"
    echo "Left in $DIR (not ours; remove it yourself if you don't need it):"
    while IFS= read -r item; do
      echo "  ${item##*/}"
    done <<<"$left"
  fi
  echo ""
  echo "Kept: your settings and update state in \"$DATA_DIR\"."
  echo "  To remove them: rm -rf \"$DATA_DIR\""
  if [[ "$CFG_STATE" != link ]]; then
    while IFS= read -r backup; do
      [[ -n "$backup" ]] || continue
      if [[ "$remaining" == 0 ]]; then echo "Config backups left behind (remove them when you don't need them):"; fi
      remaining=$((remaining + 1))
      echo "  $backup"
    done <<<"$(list_backups "$CFG_REAL")"
  fi
  echo "In Claude Code, if you added it there: claude mcp remove $ENTRY_NAME -s user"
}

# ---- main ----

announce_overrides() {
  local var
  for var in $TEST_OVERRIDE_VARS; do
    if [[ -n "${!var+x}" ]]; then echo "test override in use: $var"; fi
  done
}

main() {
  local status_only=false uninstall=false
  [[ -n "${HOME:-}" && "${HOME:-}" == /* ]] || die "HOME must be an absolute path"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir)
        [[ $# -ge 2 && -n "$2" ]] || die "--dir needs a folder path"
        DIR_ARG="$2"
        shift 2
        ;;
      --dir=*)
        DIR_ARG="${1#--dir=}"
        [[ -n "$DIR_ARG" ]] || die "--dir needs a folder path"
        shift
        ;;
      --data-dir)
        [[ $# -ge 2 && -n "$2" ]] || die "--data-dir needs a folder path"
        DATA_DIR_ARG="$2"
        shift 2
        ;;
      --data-dir=*)
        DATA_DIR_ARG="${1#--data-dir=}"
        [[ -n "$DATA_DIR_ARG" ]] || die "--data-dir needs a folder path"
        shift
        ;;
      --status) status_only=true; shift ;;
      --uninstall) uninstall=true; shift ;;
      --install-bun) INSTALL_BUN_OK=true; shift ;;
      --allow-downgrade) ALLOW_DOWNGRADE=true; shift ;;
      --no-input) NO_INPUT=true; shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      --replace-entry) REPLACE_ENTRY=true; shift ;;
      --no-open) NO_OPEN_FLAG=true; shift ;;
      --yes | -y) YES=true; shift ;;
      --help | -h) usage; exit 0 ;;
      *) die "Unknown argument: $1 (try --help)" ;;
    esac
  done
  [[ "$status_only" != true || "$uninstall" != true ]] || die "--status and --uninstall can't be used together"
  [[ "$DRY_RUN" != true || ("$status_only" != true && "$uninstall" != true) ]] || die "--dry-run is for the install; it can't be used with --status or --uninstall"
  [[ "$(uname -s)" == Darwin ]] || die "This installer is for macOS"
  announce_overrides
  TTY_PATH="${TLDRAW_INSTALL_TTY:-/dev/tty}"
  # --no-input (and --dry-run, which asks nothing) never reads from a terminal.
  if [[ "$NO_INPUT" == true || "$DRY_RUN" == true ]]; then TTY_PATH=/dev/null; fi
  BASE="${TLDRAW_INSTALL_BASE-$SITE_BASE_DEFAULT}"
  BASE="${BASE%/}"
  if [[ -n "$BASE" ]]; then
    base_allowed "$BASE" TLDRAW_INSTALL_BASE || die "TLDRAW_INSTALL_BASE must be https, http://127.0.0.1, http://localhost or file://"
  fi
  CLAUDE_APP="${TLDRAW_INSTALL_CLAUDE_APP:-/Applications/Claude.app}"
  TLDRAW_APP="${TLDRAW_TLDRAW_APP:-/Applications/tldraw office.app}"
  CFG_PATH_DEFAULT="${TLDRAW_CLAUDE_CONFIG:-${HOME%/}/Library/Application Support/Claude/claude_desktop_config.json}"
  LOG_DIR="${TLDRAW_CLAUDE_LOGS:-${HOME%/}/Library/Logs/Claude}"
  find_apps
  resolve_dir
  resolve_data_dir
  if [[ "$status_only" == true ]]; then
    do_status
    return 0
  fi
  open_tty
  if [[ "$uninstall" == true ]]; then
    do_uninstall
    return 0
  fi
  do_install
}

# One compound command, so a download cut off anywhere (even right after `main`) can't run a half script.
{ main "$@"; exit $?; }
