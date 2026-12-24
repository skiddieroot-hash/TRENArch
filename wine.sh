#!/usr/bin/env bash
# ==============================================================================
#  TRENARCH :: PURE-WOW64 WINE + AMD VEGA 3 VULKAN + DXVK (ZERO MULTILIB BLOAT)
# ==============================================================================
#  Usage:
#    ./wine.sh                     Full install + WoW64 prefix, DXVK & helper
#    ./wine.sh --configs-only      Skip pacman installs, reapply prefix & DXVK
#    ./wine.sh --staging           Install wine-staging instead of wine
#    ./wine.sh --wayland           Enable Wine's native Wayland graphics driver
#    ./wine.sh --no-dxvk           Skip DXVK download & DLL overrides
#    ./wine.sh --prefix <dir>      Target custom WINEPREFIX (default: ~/.wine)
#    ./wine.sh --with-winetricks   Also install winetricks + cabextract
#    ./wine.sh --with-mono-gecko   Also install wine-mono + wine-gecko
#    ./wine.sh -h, --help          Show this help message
# ==============================================================================

set -Eeuo pipefail

# --- Styling (Stark Monochrome + Dark Red, matches trenarch.sh & sober.sh) ----
readonly C_RST='\033[0m'
readonly C_BOLD='\033[1m'
readonly C_RED='\033[38;5;160m'
readonly C_WHT='\033[38;5;255m'
readonly C_GRY='\033[38;5;244m'

log()  { printf "${C_RED}::${C_RST} ${C_BOLD}${C_WHT}%s${C_RST}\n" "$*"; }
sub()  { printf "   ${C_GRY}-> %s${C_RST}\n" "$*"; }
warn() { printf "${C_RED}[!] %s${C_RST}\n" "$*" >&2; }

# --- Error & Cleanup Traps ----------------------------------------------------
SUDO_KEEPALIVE_PID=""
TMP_DIR=""
BACKUP_DIR=""
BACKUPS_CREATED=0

cleanup() {
  if [[ -n "$SUDO_KEEPALIVE_PID" ]]; then
    kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
  fi
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR" 2>/dev/null || true
  fi
}

on_err() {
  local line="$1" cmd="$2"
  printf "\n${C_RED}[FATAL] Failed at line %s: %s${C_RST}\n" "$line" "$cmd" >&2
  cleanup
  exit 1
}

trap cleanup EXIT
trap 'on_err "$LINENO" "$BASH_COMMAND"' ERR

# --- Defaults & CLI Flags -----------------------------------------------------
CONFIGS_ONLY=0
USE_STAGING=0
USE_WAYLAND=0
INSTALL_DXVK=1
WITH_WINETRICKS=0
WITH_MONO_GECKO=0
PREFIX_ARG=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configs-only)
      CONFIGS_ONLY=1
      shift
      ;;
    --staging)
      USE_STAGING=1
      shift
      ;;
    --wayland)
      USE_WAYLAND=1
      shift
      ;;
    --no-dxvk)
      INSTALL_DXVK=0
      shift
      ;;
    --with-winetricks)
      WITH_WINETRICKS=1
      shift
      ;;
    --with-mono-gecko)
      WITH_MONO_GECKO=1
      shift
      ;;
    --prefix)
      if [[ $# -lt 2 || -z "$2" ]]; then
        warn "--prefix requires a directory path (e.g. --prefix ~/.wine-games)."
        exit 1
      fi
      PREFIX_ARG="$2"
      shift 2
      ;;
    --prefix=*)
      PREFIX_ARG="${1#--prefix=}"
      if [[ -z "$PREFIX_ARG" ]]; then
        warn "--prefix requires a non-empty directory path."
        exit 1
      fi
      shift
      ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0
      ;;
    *)
      warn "Unknown flag: $1 (use --help)"
      exit 1
      ;;
  esac
done

# --- Pre-Flight Checks --------------------------------------------------------
if [[ $EUID -eq 0 ]]; then
  warn "Run as your normal user (not root). Wine prefixes belong to your user."
  exit 1
fi

if [[ ! -f /etc/arch-release ]]; then
  warn "Arch Linux (/etc/arch-release) not detected. Aborting."
  exit 1
fi

if [[ -z "${HOME:-}" ]]; then
  warn "HOME is not set. Aborting."
  exit 1
fi

if [[ -n "$PREFIX_ARG" ]]; then
  PREFIX_ARG="${PREFIX_ARG/#\~/$HOME}"
  export WINEPREFIX="$PREFIX_ARG"
else
  export WINEPREFIX="${WINEPREFIX:-$HOME/.wine}"
fi

readonly DXVK_CACHE="$HOME/.cache/trenarch-dxvk"
readonly HELPER_BIN="$HOME/.local/bin/wine-play"
BACKUP_DIR="$HOME/.rice-backups/wine-$(date +%Y%m%d-%H%M%S)"
DXVK_VERSION="skipped"
PATH_STATUS="already configured"

backup_if_exists() {
  local target="$1"
  if [[ -e "$target" ]]; then
    local rel="${target#/}"
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -a "$target" "$BACKUP_DIR/$rel"
    BACKUPS_CREATED=1
  fi
}

# ==============================================================================
#  1. MINIMAL PURE-WOW64 WINE & AMD VEGA 3 VULKAN PACKAGES (NO MULTILIB)
# ==============================================================================
install_packages() {
  local wine_pkg="wine"
  if [[ $USE_STAGING -eq 1 ]]; then
    wine_pkg="wine-staging"
  fi

  log "Installing pure-WoW64 ${wine_pkg} + AMD Vega 3 Vulkan stack (zero multilib)..."

  local PKGS=(
    "$wine_pkg"
    vulkan-radeon
    vulkan-icd-loader
    gnutls
    libpulse
    gamemode
    curl
    jq
  )

  if [[ $WITH_WINETRICKS -eq 1 ]]; then
    PKGS+=(winetricks cabextract)
  fi
  if [[ $WITH_MONO_GECKO -eq 1 ]]; then
    PKGS+=(wine-mono wine-gecko)
  fi

  sudo pacman -S --needed --noconfirm "${PKGS[@]}"

  # Load kernel ntsync immediately (wine depends on ntsync-autoload for reboots)
  if [[ ! -e /dev/ntsync ]]; then
    sudo modprobe ntsync 2>/dev/null || true
  fi

  sub "Installed ${wine_pkg} + vulkan-radeon + gnutls without enabling [multilib]."
}

# ==============================================================================
#  2. INITIALIZE PURE-WOW64 PREFIX & SWAY/GAMING REGISTRY TWEAKS
# ==============================================================================
configure_prefix() {
  log "Initializing WoW64 prefix at ${WINEPREFIX}..."

  if ! command -v wine >/dev/null 2>&1; then
    warn "wine binary not found. Run ./wine.sh without --configs-only first."
    exit 1
  fi

  mkdir -p "$(dirname "$WINEPREFIX")"

  # Suppress Mono/Gecko interactive popups during automated prefix creation
  WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=" wineboot -u >/dev/null 2>&1
  wineserver -w 2>/dev/null || true

  # Graphics driver: XWayland default (safest cursor capture) or native Wayland
  if [[ $USE_WAYLAND -eq 1 ]]; then
    WINEDEBUG=-all wine reg add 'HKEY_CURRENT_USER\Software\Wine\Drivers' \
      /v Graphics /t REG_SZ /d 'wayland' /f >/dev/null 2>&1
    sub "Graphics driver set to native Wayland (HKCU\\Software\\Wine\\Drivers)."
  else
    WINEDEBUG=-all wine reg delete 'HKEY_CURRENT_USER\Software\Wine\Drivers' \
      /v Graphics /f >/dev/null 2>&1 || true
    # Prevent Sway/XWayland focus loss breaking keyboard input in games
    WINEDEBUG=-all wine reg add 'HKEY_CURRENT_USER\Software\Wine\X11 Driver' \
      /v UseTakeFocus /t REG_SZ /d 'N' /f >/dev/null 2>&1
    sub "Graphics driver: XWayland default (UseTakeFocus=N for Sway focus stability)."
  fi

  # Disable crash dialog popup windows that hang fullscreen games
  WINEDEBUG=-all wine reg add 'HKEY_CURRENT_USER\Software\Wine\WineDbg' \
    /v ShowCrashDialog /t REG_DWORD /d 0 /f >/dev/null 2>&1

  # Route audio cleanly through PipeWire's PulseAudio bridge
  WINEDEBUG=-all wine reg add 'HKEY_CURRENT_USER\Software\Wine\Drivers' \
    /v Audio /t REG_SZ /d 'pulse' /f >/dev/null 2>&1

  wineserver -w 2>/dev/null || true
  sub "Prefix ready (PulseAudio/PipeWire audio, crash dialogs disabled)."
}

# ==============================================================================
#  3. DXVK (D3D8/9/10/11 OVER AMD RADV VULKAN)
# ==============================================================================
install_dxvk() {
  if [[ $INSTALL_DXVK -eq 0 ]]; then
    log "Skipping DXVK installation (--no-dxvk)..."
    sub "Prefix uses Wine's built-in wined3d renderer."
    return 0
  fi

  log "Installing latest DXVK into ${WINEPREFIX} (D3D8/9/10/11 -> Vulkan)..."

  local sys32="$WINEPREFIX/drive_c/windows/system32"
  local syswow64="$WINEPREFIX/drive_c/windows/syswow64"
  if [[ ! -d "$sys32" || ! -d "$syswow64" ]]; then
    warn "Expected 64-bit WoW64 directories ($sys32 & $syswow64) not found."
    exit 1
  fi

  mkdir -p "$DXVK_CACHE"
  local tarball=""
  local dl_url=""
  local release_json=""

  if release_json="$(curl -fsSL --connect-timeout 10 --max-time 25 \
      "https://api.github.com/repos/doitsujin/dxvk/releases/latest" 2>/dev/null)"; then
    dl_url="$(printf '%s' "$release_json" | jq -r \
      '.assets[] | select(.name | test("^dxvk-[0-9].*\\.tar\\.gz$")) | .browser_download_url' \
      | head -n 1 || true)"
  fi

  if [[ -n "$dl_url" ]]; then
    local fname
    fname="$(basename "$dl_url")"
    tarball="$DXVK_CACHE/$fname"
    if [[ ! -f "$tarball" ]]; then
      sub "Downloading ${fname}..."
      if ! curl -fsSL --retry 2 -o "${tarball}.part" "$dl_url"; then
        rm -f "${tarball}.part"
        warn "DXVK download failed. Check network or re-run ./wine.sh --configs-only."
        exit 1
      fi
      mv "${tarball}.part" "$tarball"
    else
      sub "Using cached ${fname}."
    fi
  else
    # Fallback to newest cached tarball if GitHub API is rate-limited or offline
    tarball="$(find "$DXVK_CACHE" -maxdepth 1 -type f -name 'dxvk-*.tar.gz' 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -z "$tarball" ]]; then
      warn "Could not reach GitHub releases for DXVK and no cached tarball found."
      exit 1
    fi
    sub "GitHub unreachable — using cached $(basename "$tarball")."
  fi

  TMP_DIR="$(mktemp -d)"
  tar -xzf "$tarball" -C "$TMP_DIR"

  local extracted
  extracted="$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d -name 'dxvk-*' | head -n 1 || true)"
  if [[ -z "$extracted" || ! -d "$extracted/x64" || ! -d "$extracted/x32" ]]; then
    warn "Unexpected DXVK archive layout in $(basename "$tarball")."
    exit 1
  fi

  cp -f "$extracted"/x64/*.dll "$sys32/"
  cp -f "$extracted"/x32/*.dll "$syswow64/"

  local dll
  for dll in d3d8 d3d9 d3d10core d3d11 dxgi; do
    WINEDEBUG=-all wine reg add 'HKEY_CURRENT_USER\Software\Wine\DllOverrides' \
      /v "$dll" /t REG_SZ /d 'native,builtin' /f >/dev/null 2>&1
  done
  wineserver -w 2>/dev/null || true

  DXVK_VERSION="$(basename "$extracted")"
  sub "Installed ${DXVK_VERSION} (x64 -> system32, x32 -> syswow64) + DLL overrides."
}

# ==============================================================================
#  4. ZERO-BLOAT LAUNCH HELPER (~/.local/bin/wine-play) & AUTO PATH SETUP
# ==============================================================================
install_helper() {
  log "Installing wine-play helper & configuring PATH..."
  backup_if_exists "$HELPER_BIN"
  mkdir -p "$(dirname "$HELPER_BIN")"

  cat << 'EOF' > "$HELPER_BIN"
#!/usr/bin/env bash
# Minimal Wine + DXVK + GameMode game runner (TRENArch)
# Usage: wine-play [--hud] [--wayland] [--prefix <dir>] /path/to/game.exe [args...]
set -euo pipefail

HUD=0
WAYLAND=0
PREFIX="${WINEPREFIX:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --hud)     HUD=1; shift ;;
    --wayland) WAYLAND=1; shift ;;
    --prefix)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "Error: --prefix requires a directory path." >&2
        exit 1
      fi
      PREFIX="$2"
      shift 2
      ;;
    --prefix=*)
      PREFIX="${1#--prefix=}"
      if [[ -z "$PREFIX" ]]; then
        echo "Error: --prefix requires a non-empty directory path." >&2
        exit 1
      fi
      shift
      ;;
    -h|--help)
      echo "Usage: wine-play [--hud] [--wayland] [--prefix <dir>] /path/to/game.exe [args...]"
      exit 0
      ;;
    --) shift; break ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *)  break ;;
  esac
done

if [[ $# -lt 1 ]]; then
  echo "Usage: wine-play [--hud] [--wayland] [--prefix <dir>] /path/to/game.exe [args...]" >&2
  exit 1
fi

if [[ -n "$PREFIX" ]]; then
  PREFIX="${PREFIX/#\~/$HOME}"
  export WINEPREFIX="$PREFIX"
else
  export WINEPREFIX="$HOME/.wine"
fi

export WINEDEBUG="${WINEDEBUG:--all}"
export DXVK_LOG_LEVEL="${DXVK_LOG_LEVEL:-none}"
export DXVK_STATE_CACHE_PATH="${DXVK_STATE_CACHE_PATH:-$HOME/.cache/dxvk-cache}"
mkdir -p "$DXVK_STATE_CACHE_PATH"

if [[ $HUD -eq 1 ]]; then
  export DXVK_HUD="devinfo,fps,frametimes"
fi

if [[ $WAYLAND -eq 1 ]]; then
  unset DISPLAY
fi

EXE="$1"
shift

if [[ -f "$EXE" ]]; then
  cd "$(dirname -- "$EXE")"
  TARGET="$(basename -- "$EXE")"
else
  TARGET="$EXE"
fi

if command -v gamemoderun >/dev/null 2>&1; then
  exec gamemoderun wine "$TARGET" "$@"
else
  exec wine "$TARGET" "$@"
fi
EOF
  chmod +x "$HELPER_BIN"

  # Automatically add ~/.local/bin to PATH in ~/.bashrc (and ~/.zshrc if present)
  local rc_updated=()
  local rc_file
  for rc_file in "$HOME/.bashrc" "$HOME/.zshrc"; do
    if [[ "$rc_file" == "$HOME/.bashrc" || -f "$rc_file" ]]; then
      if [[ ! -f "$rc_file" ]] || ! grep -Fq '.local/bin' "$rc_file"; then
        backup_if_exists "$rc_file"
        printf '\n# TRENArch local binaries (wine-play, sway-status)\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$rc_file"
        rc_updated+=("$(basename "$rc_file")")
      fi
    fi
  done

  if [[ ${#rc_updated[@]} -gt 0 ]]; then
    PATH_STATUS="added to ${rc_updated[*]} (run: source ~/.bashrc)"
    sub "Added ~/.local/bin to PATH in ${rc_updated[*]}."
  else
    PATH_STATUS="OK (~/.local/bin already in shell rc)"
    sub "PATH already includes ~/.local/bin."
  fi

  sub "Installed helper: ~/.local/bin/wine-play (GameMode + DXVK state cache + CWD)."
}

# ==============================================================================
#  5. POST-INSTALL VERIFICATION AUDIT
# ==============================================================================
run_audit() {
  log "Running post-install verification audit..."
  printf "\n"

  local wine_ver="missing"
  local multilib_count="0"
  local vk_icd="missing"
  local ntsync_st="unavailable"
  local gfx_drv="XWayland (default)"
  local helper_st="missing"

  if command -v wine >/dev/null 2>&1; then
    wine_ver="$(wine --version 2>/dev/null || echo unknown)"
  fi

  if command -v pacman >/dev/null 2>&1; then
    multilib_count="$(pacman -Qq 2>/dev/null | grep -c '^lib32-' || true)"
  fi

  if [[ -f /usr/share/vulkan/icd.d/radeon_icd.x86_64.json ]]; then
    vk_icd="OK (radeon_icd.x86_64.json)"
  fi

  if [[ -e /dev/ntsync ]]; then
    ntsync_st="active (/dev/ntsync)"
  elif modinfo ntsync >/dev/null 2>&1; then
    ntsync_st="module available (reboot or modprobe ntsync)"
  fi

  if [[ $USE_WAYLAND -eq 1 ]]; then
    gfx_drv="native Wayland"
  fi

  if [[ -x "$HELPER_BIN" ]]; then
    helper_st="OK (~/.local/bin/wine-play)"
  fi

  sub "Wine version:           ${wine_ver}"
  sub "lib32-* packages:       ${multilib_count} (pure WoW64)"
  sub "AMD Vega Vulkan ICD:    ${vk_icd}"
  sub "Kernel NTSync:          ${ntsync_st}"
  sub "WINEPREFIX:             ${WINEPREFIX}"
  sub "DXVK:                   ${DXVK_VERSION}"
  sub "Graphics driver:        ${gfx_drv}"
  sub "Launch helper:          ${helper_st}"
  sub "Shell PATH:             ${PATH_STATUS}"

  local backup_msg="none (fresh files)"
  if [[ $BACKUPS_CREATED -eq 1 ]]; then
    backup_msg="$BACKUP_DIR"
  fi

  printf "\n${C_BOLD}${C_WHT}==============================================================${C_RST}\n"
  printf "${C_RED}  WINE COMPLETE.${C_RST} Backups saved in: ${C_GRY}%s${C_RST}\n" "$backup_msg"
  printf "${C_BOLD}${C_WHT}==============================================================${C_RST}\n"
  printf "${C_GRY}Quick usage:\n"
  printf "  1. Reload shell once:    source ~/.bashrc\n"
  printf "  2. Run a game:           wine-play /path/to/game.exe\n"
  printf "  3. Verify DXVK + FPS:    wine-play --hud /path/to/game.exe${C_RST}\n\n"
}

# --- Main Execution -----------------------------------------------------------
main() {
  printf "\n${C_BOLD}${C_RED}  TRENARCH // WINE SETUP${C_RST}\n\n"

  if [[ $CONFIGS_ONLY -eq 0 ]]; then
    log "Authenticating sudo..."
    sudo -v
    ( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) &
    SUDO_KEEPALIVE_PID=$!
    install_packages
  fi

  configure_prefix
  install_dxvk
  install_helper
  run_audit
}

main "$@"
