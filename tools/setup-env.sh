#!/usr/bin/env bash
# setup-env.sh — install the toolchain this repo needs (Ruby + trmnlp, .NET SDK, preview and lint tools).
# Usage: bash tools/setup-env.sh [--skip-ruby] [--skip-dotnet] [--skip-node] [--skip-lint-tools] [--skip-geo]
#
# Idempotent: every step is skipped when a good-enough version is already present.
# Intended for Debian/Ubuntu: a cloud container or a dev box. Needs no root except for
# installing shellcheck with apt, which uses sudo.
# Ruby is built from source by rbenv when the system Ruby is too old, which takes
# several minutes; that is the slow step.
#
# A Ruby or .NET SDK failure is fatal. Any other step that fails is reported at the end and the
# script still exits 0, so one unreachable download does not block the rest of the setup.

set -euo pipefail

# Keep these in sync with .github/workflows/plugins.yml and tests.yml.
RUBY_VERSION="4.0.2"        # workflow pins ruby-version 4.0
RUBY_MIN="3.4"              # trmnl_preview 0.11.0 requires >= 3.4
TRMNLP_VERSION="0.11.0"     # pinned in the plugins workflow
DOTNET_CHANNEL="10.0"
PLAYWRIGHT_CLI_VERSION="0.1.27"
POWERSHELL_VERSION="7.6.0"  # pinned: a later package failed to install as a .NET tool

# Published geographic dataset. The hash is of the decompressed file. Keep in sync with
# api/docs/geographic-telemetry.md.
GEO_DATA_URL="https://github.com/lucaspimentel/trmnl-plugins/releases/download/geo-data-20260829/geo.sqlite.gz"
GEO_DATA_SHA256="e078cebe70c1fcab850666a1dd145affcb44bb72c8eebf72b89952223a76a3d5"
GEO_DATA_PATH="$HOME/.local/share/trmnl-plugins/geo.sqlite"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SKIP_RUBY=false
SKIP_DOTNET=false
SKIP_NODE=false
SKIP_LINT_TOOLS=false
SKIP_GEO=false
for arg in "$@"; do
  case "$arg" in
    --skip-ruby) SKIP_RUBY=true ;;
    --skip-dotnet) SKIP_DOTNET=true ;;
    --skip-node) SKIP_NODE=true ;;
    --skip-lint-tools) SKIP_LINT_TOOLS=true ;;
    --skip-geo) SKIP_GEO=true ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

log() { printf '\n==> %s\n' "$*"; }

# Runs a step whose failure should not stop the script. Bash ignores `set -e` inside a function
# called this way, so these steps must return non-zero explicitly.
FAILED=()
optional() {
  local label="$1"; shift
  if ! "$@"; then
    FAILED+=("$label")
    log "WARNING: $label failed; continuing"
  fi
}

# Environment this repo needs in every future shell. Kept in its own file, sourced
# from the first line of ~/.bashrc for interactive shells. That is not enough on its
# own: `bash -c`, which is how Claude Code and CI run commands, reads no startup file
# at all, so see setup_path_wrappers below for how the tools reach those shells.
ENV_FILE="$HOME/.trmnl-plugins-env.sh"

persist() {
  grep -qF "$1" "$ENV_FILE" 2>/dev/null || printf '%s\n' "$1" >> "$ENV_FILE"
}

setup_shell_file() {
  [ -f "$ENV_FILE" ] || printf '# Written by trmnl-plugins tools/setup-env.sh\n' > "$ENV_FILE"
  local hook=". \"\$HOME/.trmnl-plugins-env.sh\"  # trmnl-plugins"
  if ! grep -qF 'trmnl-plugins-env.sh' "$HOME/.bashrc" 2>/dev/null; then
    printf '%s\n' "$hook" | cat - "$HOME/.bashrc" > "$HOME/.bashrc.tmp" 2>/dev/null \
      && mv "$HOME/.bashrc.tmp" "$HOME/.bashrc"
    log "Sourcing $ENV_FILE from the top of ~/.bashrc"
  fi
}

# trmnlp reads UTF-8 templates. Under the C/POSIX locale Ruby defaults its
# external encoding to US-ASCII and `trmnlp lint` dies with
# "invalid byte sequence in US-ASCII" on the first non-ASCII character.
setup_locale() {
  case "${LANG:-}" in
    *UTF-8|*utf8) log "Locale $LANG is already UTF-8" ;;
    *)
      log "Setting LANG=C.UTF-8 (trmnlp fails on UTF-8 templates under the C locale)"
      export LANG=C.UTF-8 LC_ALL=C.UTF-8
      ;;
  esac
  # Persisted even when this shell is already UTF-8: the wrappers below source this
  # file from shells that may not be.
  persist "export LANG=${LANG:-C.UTF-8}"
  persist "export LC_ALL=${LC_ALL:-${LANG:-C.UTF-8}}"
}

# Compares dotted versions: version_ge 3.4.9 3.4 -> true
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; }

# --- Ruby + trmnlp -----------------------------------------------------------

setup_ruby() {
  local current=""
  command -v ruby >/dev/null && current="$(ruby -e 'print RUBY_VERSION')"

  # rbenv's shims directory is not on PATH in every image. Add it whenever rbenv is
  # present, not just on the branch that installs: a later run finds a good-enough
  # Ruby, skips the install, and would otherwise never see the gems it put there.
  if command -v rbenv >/dev/null; then
    PATH="$(rbenv root)/shims:$PATH"
    export PATH
    persist 'command -v rbenv >/dev/null && eval "$(rbenv init - bash)"'
    hash -r
    current=""
    command -v ruby >/dev/null && current="$(ruby -e 'print RUBY_VERSION')"
  fi

  if [ -n "$current" ] && version_ge "$current" "$RUBY_MIN"; then
    log "Ruby $current already satisfies >= $RUBY_MIN"
  elif command -v rbenv >/dev/null; then
    log "Ruby ${current:-none} is below $RUBY_MIN; installing $RUBY_VERSION with rbenv (slow, builds from source)"
    rbenv install -s "$RUBY_VERSION"
    rbenv global "$RUBY_VERSION"
    rbenv rehash
    hash -r
    log "Ruby is now $(ruby -e 'print RUBY_VERSION')"
  else
    echo "Ruby ${current:-none} is below $RUBY_MIN and rbenv is not installed." >&2
    echo "Install rbenv (https://github.com/rbenv/rbenv) or a Ruby >= $RUBY_MIN, then re-run." >&2
    return 1
  fi

  if [ "$(trmnlp version 2>/dev/null)" = "$TRMNLP_VERSION" ]; then
    log "trmnl_preview $TRMNLP_VERSION already installed"
  else
    log "Installing trmnl_preview $TRMNLP_VERSION"
    gem install trmnl_preview -v "$TRMNLP_VERSION" --no-document
    command -v rbenv >/dev/null && rbenv rehash || true
  fi
}

# --- .NET SDK ----------------------------------------------------------------

setup_dotnet() {
  # A previous run installs to $HOME/.dotnet, which is only on PATH in later shells.
  if [ -x "$HOME/.dotnet/dotnet" ]; then
    export PATH="$HOME/.dotnet:$PATH"
    persist 'export DOTNET_ROOT="$HOME/.dotnet"'
    persist 'export PATH="$HOME/.dotnet:$PATH"'
  fi
  if command -v dotnet >/dev/null && dotnet --list-sdks | grep -q "^${DOTNET_CHANNEL%.*}\."; then
    log ".NET SDK $(dotnet --version) already installed"
    return 0
  fi

  log "Installing .NET SDK $DOTNET_CHANNEL to \$HOME/.dotnet"
  curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
  bash /tmp/dotnet-install.sh --channel "$DOTNET_CHANNEL" --install-dir "$HOME/.dotnet"
  rm -f /tmp/dotnet-install.sh
  export PATH="$HOME/.dotnet:$PATH"
  # dotnet is not on PATH for later shells unless this is persisted.
  persist 'export DOTNET_ROOT="$HOME/.dotnet"'
  persist 'export PATH="$HOME/.dotnet:$PATH"' 
}

restore_packages() {
  log "Restoring NuGet packages"
  local project failed=0
  for project in \
    api/TrmnlApi.slnx \
    legacy-proxy/tests/TrmnlLegacyProxy.Tests/TrmnlLegacyProxy.Tests.csproj \
    tools/Trmnl.Cli/Trmnl.Cli.csproj; do
    dotnet restore "$REPO_ROOT/$project" || failed=1
  done
  return "$failed"
}

# --- Node / Playwright -------------------------------------------------------

setup_node() {
  # Only the preview scripts' --screenshot needs a browser driver; skip when Node is
  # absent, since linting and pushing plugins do not use it.
  if ! command -v node >/dev/null; then
    log "Node not found; skipping playwright-cli (only needed for --screenshot)"
    return 0
  fi

  # The fallback prefix below may not be on PATH yet. Not exported here: pick_link_dir relies on
  # PATH to tell which directories later shells can see.
  if [ "$(PATH="$PATH:$HOME/.local/bin" playwright-cli --version 2>/dev/null)" = "$PLAYWRIGHT_CLI_VERSION" ]; then
    log "playwright-cli $PLAYWRIGHT_CLI_VERSION already installed"
  else
    log "Installing playwright-cli $PLAYWRIGHT_CLI_VERSION"
    local prefix
    prefix="$(npm prefix -g)" || return 1
    # A distro's Node has a root-owned global prefix.
    if [ ! -w "$prefix/lib/node_modules" ]; then
      prefix="$HOME/.local"
      persist 'export PATH="$PATH:$HOME/.local/bin"'
    fi
    npm install -g --prefix "$prefix" "@playwright/cli@$PLAYWRIGHT_CLI_VERSION" || return 1
  fi

  if [ -z "${PREVIEW_BROWSER:-}" ] && [ ! -x /opt/google/chrome/chrome ]; then
    log "Chrome not found; preview screenshots need it. Install it with:"
    echo "    playwright-cli install-browser chrome"
    echo "or set PREVIEW_BROWSER to a browser you have (msedge, firefox, webkit)."
  fi
}

# --- Script linters (.github/workflows/tools.yml) ----------------------------

setup_shellcheck() {
  if command -v shellcheck >/dev/null; then
    log "shellcheck already installed"
    return 0
  fi
  log "Installing shellcheck"
  local sudo=()
  if [ "$(id -u)" -ne 0 ]; then
    sudo true || return 1  # one prompt; without this a refusal would be asked again per command
    sudo=(sudo)
  fi
  "${sudo[@]}" apt-get install -y shellcheck && return 0
  # The package lists may be missing or stale. An unrelated broken source fails the update
  # without affecting shellcheck, so let the install decide.
  "${sudo[@]}" apt-get update || true
  "${sudo[@]}" apt-get install -y shellcheck
}

setup_powershell() {
  # The tool's launcher finds a runtime outside the system locations only through this.
  if [ -x "$HOME/.dotnet/dotnet" ]; then export DOTNET_ROOT="$HOME/.dotnet"; fi
  export PATH="$PATH:$HOME/.dotnet/tools"

  if command -v pwsh >/dev/null; then
    log "PowerShell already installed"
  else
    log "Installing PowerShell $POWERSHELL_VERSION"
    dotnet tool install -g PowerShell --version "$POWERSHELL_VERSION" || return 1
    hash -r
  fi

  if [ -x "$HOME/.dotnet/tools/pwsh" ]; then
    persist 'export PATH="$PATH:$HOME/.dotnet/tools"'
  fi

  # shellcheck disable=SC2016  # PowerShell variables, not shell ones
  pwsh -NoProfile -Command '
    $ErrorActionPreference = "Stop"
    if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) {
      Install-Module PSScriptAnalyzer -Scope CurrentUser -Force
    }' || return 1
  log "PSScriptAnalyzer is installed"
}

# --- Geographic dataset ------------------------------------------------------

geo_hash_ok() { echo "$GEO_DATA_SHA256  $1" | sha256sum -c --status 2>/dev/null; }

setup_geo() {
  if geo_hash_ok "$GEO_DATA_PATH"; then
    log "Geographic dataset already installed"
  else
    log "Downloading the geographic dataset to $GEO_DATA_PATH"
    local tmp="$GEO_DATA_PATH.download"
    mkdir -p "$(dirname "$GEO_DATA_PATH")" || return 1
    # Checked before it replaces anything, so a bad download leaves an older copy working.
    if ! { curl -fsSL "$GEO_DATA_URL" | gunzip > "$tmp" && geo_hash_ok "$tmp"; }; then
      rm -f "$tmp"
      echo "Download failed or did not match the expected sha256." >&2
      return 1
    fi
    mv "$tmp" "$GEO_DATA_PATH" || return 1
  fi
  # The dotnet wrapper sources this file, so `dotnet run` finds the dataset. An existing value wins.
  # shellcheck disable=SC2016  # expanded when the file is sourced
  persist 'export Geo__DatabasePath="${Geo__DatabasePath:-$HOME/.local/share/trmnl-plugins/geo.sqlite}"'
}

# --- Reachability from non-interactive shells --------------------------------

# ~/.bashrc is only read by interactive shells. Claude Code and CI invoke tools
# through `bash -c`, which reads no startup file, so rbenv shims and $HOME/.dotnet
# would be invisible there no matter where the hook is placed in ~/.bashrc. Put a
# wrapper for each tool in a directory that is already on the default PATH; the
# wrapper sources $ENV_FILE itself, which also fixes the locale trmnlp needs.
#
# ~/.local/bin, not /usr/local/bin: a container image may link `ruby` and `bundle`
# there for its own system Ruby, and this repo needs a newer one -- overriding them
# would change the Ruby every other tool in the container sees.
LINK_DIR=""

pick_link_dir() {
  local d
  mkdir -p "$HOME/.local/bin" 2>/dev/null || true
  for d in "$HOME/.local/bin" /usr/local/bin; do
    if [ -d "$d" ] && [ -w "$d" ] && case ":$PATH:" in *":$d:"*) true ;; *) false ;; esac; then
      LINK_DIR="$d"; return 0
    fi
  done
  log "No writable directory on PATH; tools will only be on PATH in login shells"
}

setup_path_wrappers() {
  pick_link_dir
  [ -n "$LINK_DIR" ] || return 0
  # `command -v` answers from bash's command hash, which still holds the pre-rbenv
  # /usr/local/bin/ruby this script probed before it put the shims on PATH. Without
  # this the wrappers would point back at the system Ruby they exist to bypass.
  hash -r
  local cmd target
  for cmd in ruby gem bundle bundler trmnlp dotnet pwsh; do
    target="$(command -v "$cmd" 2>/dev/null)" || continue
    [ -n "$target" ] || continue
    # Skip a wrapper this script wrote on an earlier run, or we would exec ourselves.
    case "$target" in "$LINK_DIR/$cmd") continue ;; esac
    # Unlink first: a redirection follows a symlink, and these names are often links
    # into a system toolchain -- writing through one destroys the binary it points at.
    rm -f "$LINK_DIR/$cmd"
    cat > "$LINK_DIR/$cmd" <<EOF
#!/usr/bin/env bash
# Written by trmnl-plugins tools/setup-env.sh -- makes $cmd reachable from \`bash -c\`.
. "$ENV_FILE"
exec "$target" "\$@"
EOF
    chmod +x "$LINK_DIR/$cmd"
  done
  log "Wrapped ruby, gem, bundle, trmnlp, dotnet and pwsh into $LINK_DIR for non-interactive shells"
}

# --- .env --------------------------------------------------------------------

setup_env_file() {
  if [ -f "$REPO_ROOT/.env" ]; then
    log ".env already exists; leaving it alone"
  else
    log "Creating .env from .env.example (uncomment and fill in what you need; values are in 1Password item \"trmnl\")"
    cp "$REPO_ROOT/.env.example" "$REPO_ROOT/.env"
  fi
}

setup_shell_file
setup_locale
$SKIP_RUBY   || setup_ruby
$SKIP_DOTNET || setup_dotnet
$SKIP_DOTNET || optional "NuGet restore" restore_packages
$SKIP_NODE   || optional "playwright-cli" setup_node
$SKIP_LINT_TOOLS || optional "shellcheck" setup_shellcheck
$SKIP_LINT_TOOLS || optional "PowerShell and PSScriptAnalyzer" setup_powershell
$SKIP_GEO    || optional "Geographic dataset" setup_geo
setup_path_wrappers
setup_env_file

log "Done. Versions:"
command -v ruby    >/dev/null && ruby -v
command -v trmnlp  >/dev/null && echo "trmnlp $(trmnlp version)"
command -v dotnet  >/dev/null && dotnet --version
echo
echo "These tools are on PATH for new shells, interactive or not. Load repo secrets with:"
echo "    set -a && source .env && set +a"

if [ ${#FAILED[@]} -gt 0 ]; then
  log "WARNING: these steps failed. Re-run this script to retry them:"
  printf '    %s\n' "${FAILED[@]}"
fi
