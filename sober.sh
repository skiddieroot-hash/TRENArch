#!/usr/bin/env bash
# ==============================================================================
#  TRENARCH :: SOBER (ROBLOX) MINIMAL USER-SCOPED FLATPAK + VEGA 3 TUNING
# ==============================================================================
#  Usage:
#    ./sober.sh                 Full install + config, launcher & Sway tweaks
#    ./sober.sh --configs-only  Skip pacman/flatpak installs, reapply configs
#    ./sober.sh --fps <num>     Set FramerateCap (default: 120; e.g. --fps 60)
#    ./sober.sh --no-sway       Skip Sway low-latency output tweaks
#    ./sober.sh --opengl        Force OpenGL fallback instead of Vulkan
#    ./sober.sh -h, --help      Show this help message
# ==============================================================================

set -Eeuo pipefail

# --- Styling (Stark Monochrome + Dark Red, matches trenarch.sh) ---------------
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
BACKUP_DIR=""
BACKUPS_CREATED=0

cleanup() {
  if [[ -n "$SUDO_KEEPALIVE_PID" ]]; then
    kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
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
readonly APP_ID="org.vinegarhq.Sober"
CONFIGS_ONLY=0
NO_SWAY=0
USE_OPENGL="false"
FPS_CAP="120"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configs-only)
      CONFIGS_ONLY=1
      shift
      ;;
    --no-sway)
      NO_SWAY=1
      shift
      ;;
    --opengl)
      USE_OPENGL="true"
      shift
      ;;
    --fps)
      if [[ $# -lt 2 ]]; then
        warn "--fps requires a positive integer (e.g. --fps 120 or --fps 60)."
        exit 1
      fi
      FPS_CAP="$2"
      shift 2
      ;;
    --fps=*)
      FPS_CAP="${1#--fps=}"
      shift
      ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *)
      warn "Unknown flag: $1 (use --help)"
      exit 1
      ;;
  esac
done

if [[ ! "$FPS_CAP" =~ ^[1-9][0-9]*$ ]]; then
  warn "Invalid --fps value '$FPS_CAP'. Use a positive integer like 60 or 120 (avoid 0)."
  exit 1
fi

# --- Pre-Flight Checks --------------------------------------------------------
if [[ $EUID -eq 0 ]]; then
  warn "Run as your normal user (not root). Flatpak uses --user scope."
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

# Silence Flatpak's noisy XDG_DATA_DIRS warning in fresh Sway sessions
export XDG_DATA_DIRS="${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:$HOME/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share"

readonly SOBER_CFG="$HOME/.var/app/${APP_ID}/config/sober/config.json"
readonly SOBER_GBS="$HOME/.var/app/${APP_ID}/data/sober/appData/GlobalBasicSettings_13.xml"
readonly DESKTOP_FILE="$HOME/.local/share/applications/${APP_ID}.desktop"
readonly SWAY_CFG="$HOME/.config/sway/config"

BACKUP_DIR="$HOME/.rice-backups/sober-$(date +%Y%m%d-%H%M%S)"

backup_if_exists() {
  local target="$1"
  if [[ -e "$target" ]]; then
    local rel="${target#/}"
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -a "$target" "$BACKUP_DIR/$rel"
    BACKUPS_CREATED=1
  fi
}

stop_sober_if_running() {
  if command -v flatpak >/dev/null 2>&1; then
    if flatpak ps --columns=application 2>/dev/null | grep -qx "$APP_ID"; then
      sub "Stopping running Sober instance before updating configs..."
      flatpak kill "$APP_ID" 2>/dev/null || true
      sleep 1
    fi
  fi
}

# ==============================================================================
#  1. MINIMAL PACKAGES (FLATPAK + GAMEMODE) & USER-SCOPED SOBER INSTALL
# ==============================================================================
install_sober() {
  log "Installing flatpak, gamemode & user-scoped Sober..."
  sudo pacman -S --needed --noconfirm flatpak gamemode

  flatpak remote-add --user --if-not-exists flathub \
    https://dl.flathub.org/repo/flathub.flatpakrepo >/dev/null

  if ! flatpak install --user -y --or-update flathub "$APP_ID"; then
    warn "Flatpak download failed or stalled — re-run ./sober.sh to resume."
    warn "If Jio IPv6 hangs on dl.flathub.org, disable IPv6 temporarily:"
    warn "  sudo sysctl -w net.ipv6.conf.wlan0.disable_ipv6=1"
    exit 1
  fi

  flatpak uninstall --user --unused -y >/dev/null 2>&1 || true
  sub "Installed ${APP_ID} under ~/.local/share/flatpak (zero system bloat)."
}

# ==============================================================================
#  2. SOBER CONFIG.JSON (VULKAN + LOW-VRAM + ALLOWLISTED FFLAGS)
# ==============================================================================
configure_sober_json() {
  log "Writing tuned Sober config.json (low-VRAM + allowlisted FFlags)..."
  stop_sober_if_running
  backup_if_exists "$SOBER_CFG"
  mkdir -p "$(dirname "$SOBER_CFG")"

  cat << EOF > "$SOBER_CFG"
{
  "allow_gamepad_permission": false,
  "close_on_leave": true,
  "discord_rpc_enabled": false,
  "discord_rpc_show_join_button": false,
  "enable_gamemode": true,
  "enable_hidpi": false,
  "enable_mobile_home_screen": false,
  "graphics_optimization_mode": "performance",
  "server_location_indicator_enabled": false,
  "touch_mode": "off",
  "use_console_experience": false,
  "use_libsecret": false,
  "use_opengl": ${USE_OPENGL},
  "fflags": {
    "DFFlagTextureQualityOverrideEnabled": true,
    "DFIntTextureQualityOverride": 1,
    "FIntDebugForceMSAASamples": 1,
    "DFIntCSGLevelOfDetailSwitchingDistance": 100,
    "DFIntCSGLevelOfDetailSwitchingDistanceL12": 200,
    "DFIntCSGLevelOfDetailSwitchingDistanceL23": 300,
    "DFIntCSGLevelOfDetailSwitchingDistanceL34": 400,
    "FIntGrassMovementReducedMotionFactor": 0
  }
}
EOF

  if [[ "$USE_OPENGL" == "true" ]]; then
    sub "Renderer: OpenGL fallback | TextureQuality=1 | MSAA=1x | GameMode=on."
  else
    sub "Renderer: Vulkan | TextureQuality=1 | MSAA=1x | GameMode=on."
  fi
}

# ==============================================================================
#  3. FPS CAP VIA GlobalBasicSettings_13.xml
# ==============================================================================
configure_fps_cap() {
  log "Applying FramerateCap (${FPS_CAP} FPS) to GlobalBasicSettings_13.xml..."

  if [[ ! -f "$SOBER_GBS" ]]; then
    sub "Not created yet. Launch any Roblox game once, close Sober, then re-run --configs-only."
    return 0
  fi

  if grep -q '<int name="FramerateCap">[^<]*</int>' "$SOBER_GBS"; then
    backup_if_exists "$SOBER_GBS"
    sed -i "s|<int name=\"FramerateCap\">[^<]*</int>|<int name=\"FramerateCap\">${FPS_CAP}</int>|" "$SOBER_GBS"
    sub "FramerateCap set to ${FPS_CAP} in GlobalBasicSettings_13.xml."
  else
    sub "FramerateCap tag missing. Change Maximum Frame Rate once in-game, then re-run --configs-only."
  fi
}

# ==============================================================================
#  4. FUZZEL DESKTOP LAUNCHER & ROBLOX URI HANDLER
# ==============================================================================
configure_desktop_launcher() {
  log "Creating Fuzzel launcher & roblox-player:// URI handler..."
  local flatpak_bin
  flatpak_bin="$(command -v flatpak 2>/dev/null || echo /usr/bin/flatpak)"

  backup_if_exists "$DESKTOP_FILE"
  mkdir -p "$(dirname "$DESKTOP_FILE")"

  cat << EOF > "$DESKTOP_FILE"
[Desktop Entry]
Type=Application
Name=Sober
GenericName=Roblox
Comment=Roblox runtime for Linux
Exec=${flatpak_bin} run ${APP_ID} %u
Icon=${APP_ID}
Categories=Game;
MimeType=x-scheme-handler/roblox-player;
Terminal=false
Keywords=roblox;sober;
EOF

  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
  fi
  if command -v xdg-mime >/dev/null 2>&1; then
    xdg-mime default "${APP_ID}.desktop" x-scheme-handler/roblox-player 2>/dev/null || true
  fi
  sub "Launcher installed at ~/.local/share/applications/${APP_ID}.desktop."
}

# ==============================================================================
#  5. SWAY LOW-LATENCY FULLSCREEN OUTPUT TWEAKS
# ==============================================================================
configure_sway_latency() {
  log "Configuring Sway low-latency fullscreen output..."

  if [[ $NO_SWAY -eq 1 ]]; then
    sub "Skipped (--no-sway)."
    return 0
  fi

  if [[ ! -f "$SWAY_CFG" ]]; then
    sub "No ~/.config/sway/config found — skipped."
    return 0
  fi

  if [[ ! -w "$SWAY_CFG" ]]; then
    warn "$SWAY_CFG is not writable by $USER (fix: sudo chown \"$USER:$USER\" \"$SWAY_CFG\")."
    return 0
  fi

  local panel="eDP-1"
  if command -v swaymsg >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && [[ -n "${SWAYSOCK:-}" ]]; then
    local detected
    detected="$(swaymsg -t get_outputs 2>/dev/null | jq -r '.[].name | select(startswith("eDP"))' | head -n 1 || true)"
    if [[ -n "$detected" ]]; then
      panel="$detected"
    fi
  fi

  local need_render=0
  local need_tearing=0
  if ! grep -Eq "^[[:space:]]*output[[:space:]]+${panel}[[:space:]]+max_render_time[[:space:]]+" "$SWAY_CFG"; then
    need_render=1
  fi
  if ! grep -Eq "^[[:space:]]*output[[:space:]]+${panel}[[:space:]]+allow_tearing[[:space:]]+" "$SWAY_CFG"; then
    need_tearing=1
  fi

  if [[ $need_render -eq 0 && $need_tearing -eq 0 ]]; then
    sub "Output ${panel} already tuned (max_render_time off, allow_tearing yes)."
    return 0
  fi

  backup_if_exists "$SWAY_CFG"
  {
    printf '\n### Low-Latency Fullscreen Output (sober.sh)\n'
    if [[ $need_render -eq 1 ]]; then
      printf 'output %s max_render_time off\n' "$panel"
    fi
    if [[ $need_tearing -eq 1 ]]; then
      printf 'output %s allow_tearing yes\n' "$panel"
    fi
  } >> "$SWAY_CFG"

  if command -v sway >/dev/null 2>&1; then
    if sway -C >/dev/null 2>&1; then
      if [[ -n "${SWAYSOCK:-}" ]]; then
        swaymsg reload >/dev/null 2>&1 || true
      fi
      sub "Updated ${panel} (max_render_time off, allow_tearing yes) and reloaded Sway."
    else
      warn "sway -C reported an issue — inspect with 'sway -C' (backup in $BACKUP_DIR)."
    fi
  else
    sub "Updated ${panel} (max_render_time off, allow_tearing yes)."
  fi
}

# ==============================================================================
#  6. POST-INSTALL VERIFICATION AUDIT
# ==============================================================================
run_audit() {
  log "Running post-install verification audit..."
  printf "\n"

  local installed="not installed"
  local fp_size="n/a"
  local renderer="Vulkan"
  local cfg_status="missing"
  local gm_status="missing"
  local fps_status="pending (launch once)"
  local desktop_status="missing"
  local sway_status="skipped"

  if [[ "$USE_OPENGL" == "true" ]]; then
    renderer="OpenGL"
  fi

  if command -v flatpak >/dev/null 2>&1 && flatpak info --user "$APP_ID" >/dev/null 2>&1; then
    installed="OK (--user)"
  fi

  if [[ -d "$HOME/.local/share/flatpak" ]]; then
    fp_size="$(du -sh "$HOME/.local/share/flatpak" 2>/dev/null | awk '{print $1}' || echo unknown)"
  fi

  if [[ -f "$SOBER_CFG" ]]; then
    if command -v jq >/dev/null 2>&1; then
      if jq empty "$SOBER_CFG" >/dev/null 2>&1; then
        cfg_status="OK"
      else
        cfg_status="INVALID JSON"
      fi
    else
      cfg_status="written (jq missing)"
    fi
  fi

  if command -v gamemoded >/dev/null 2>&1; then
    if gamemoded -s 2>/dev/null | grep -qi 'active'; then
      gm_status="active"
    else
      gm_status="installed"
    fi
  fi

  if [[ -f "$SOBER_GBS" ]]; then
    local val
    val="$(sed -n 's/.*<int name="FramerateCap">\([^<]*\)<\/int>.*/\1/p' "$SOBER_GBS" | head -n 1 || true)"
    if [[ -n "$val" ]]; then
      fps_status="${val} FPS"
    else
      fps_status="tag missing"
    fi
  fi

  if [[ -f "$DESKTOP_FILE" ]]; then
    desktop_status="OK"
  fi

  if [[ $NO_SWAY -eq 0 && -f "$SWAY_CFG" ]]; then
    if command -v sway >/dev/null 2>&1; then
      if sway -C >/dev/null 2>&1; then
        sway_status="OK"
      else
        sway_status="CHECK (run: sway -C)"
      fi
    else
      sway_status="written"
    fi
  fi

  sub "Sober Flatpak:          ${installed}"
  sub "Flatpak storage:        ${fp_size}"
  sub "Renderer:               ${renderer}"
  sub "config.json:            ${cfg_status}"
  sub "GameMode:               ${gm_status}"
  sub "FramerateCap:           ${fps_status}"
  sub "Fuzzel launcher:        ${desktop_status}"
  sub "Sway config syntax:     ${sway_status}"

  local backup_msg="none (fresh files)"
  if [[ $BACKUPS_CREATED -eq 1 ]]; then
    backup_msg="$BACKUP_DIR"
  fi

  printf "\n${C_BOLD}${C_WHT}==============================================================${C_RST}\n"
  printf "${C_RED}  SOBER COMPLETE.${C_RST} Backups saved in: ${C_GRY}%s${C_RST}\n" "$backup_msg"
  printf "${C_BOLD}${C_WHT}==============================================================${C_RST}\n"
  printf "${C_GRY}Post-install notes:\n"
  printf "  1. Open Fuzzel (Super+d), type 'sober', and launch.\n"
  printf "  2. In-game: press F11 for fullscreen tearing & verify with 'gamemoded -s'.\n"
  printf "  3. After first game launch, run './sober.sh --configs-only --fps %s' to lock FPS.${C_RST}\n\n" "$FPS_CAP"
}

# --- Main Execution -----------------------------------------------------------
main() {
  printf "\n${C_BOLD}${C_RED}  TRENARCH // SOBER SETUP${C_RST}\n\n"

  if [[ $CONFIGS_ONLY -eq 0 ]]; then
    log "Authenticating sudo..."
    sudo -v
    ( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) &
    SUDO_KEEPALIVE_PID=$!
    install_sober
  fi

  configure_sober_json
  configure_fps_cap
  configure_desktop_launcher
  configure_sway_latency
  run_audit
}

main "$@"
