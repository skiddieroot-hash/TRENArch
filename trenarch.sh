#!/usr/bin/env bash
# ==============================================================================
#  TRENARCH :: ARCH LINUX + SWAY ZERO-BLOAT AMOLED (#000000) RICE
# ==============================================================================
#  Usage:
#    ./trenarch.sh                 Full install + all system/user tweaks
#    ./trenarch.sh --configs-only  Skip pacman installs, reapply configs
#    ./trenarch.sh --lock-firefox  Lock Firefox CSS & user.js (chattr +i)
#    ./trenarch.sh --with-extras   Also install LibreOffice
#    ./trenarch.sh --with-ime      Also install & autostart fcitx5
# ==============================================================================

set -Eeuo pipefail

# --- Styling (Stark Monochrome + Dark Red) ------------------------------------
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

cleanup() {
  [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
  if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
    sudo chown -R "$USER:$USER" "$BACKUP_DIR" 2>/dev/null || true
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

# --- CLI Flags ----------------------------------------------------------------
CONFIGS_ONLY=0
LOCK_FIREFOX=0
WITH_EXTRAS=0
WITH_IME=0

for arg in "$@"; do
  case "$arg" in
    --configs-only) CONFIGS_ONLY=1 ;;
    --lock-firefox) LOCK_FIREFOX=1 ;;
    --with-extras)  WITH_EXTRAS=1 ;;
    --with-ime)     WITH_IME=1 ;;
    -h|--help)
      sed -n '2,11p' "$0"
      exit 0
      ;;
    *)
      warn "Unknown flag: $arg (use --help)"
      exit 1
      ;;
  esac
done

# --- Pre-Flight Checks --------------------------------------------------------
if [[ $EUID -eq 0 ]]; then
  warn "Run as your normal user (not root). The script calls sudo when needed."
  exit 1
fi

if [[ ! -f /etc/arch-release ]]; then
  warn "Arch Linux (/etc/arch-release) not detected. Aborting."
  exit 1
fi

log "Authenticating sudo..."
sudo -v
( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) &
SUDO_KEEPALIVE_PID=$!

BACKUP_DIR="$HOME/.rice-backups/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"

backup_if_exists() {
  local target="$1"
  if [[ -e "$target" ]]; then
    local rel="${target#/}"
    mkdir -p "$BACKUP_DIR/$(dirname "$rel")"
    cp -a "$target" "$BACKUP_DIR/$rel" 2>/dev/null || sudo cp -a "$target" "$BACKUP_DIR/$rel"
  fi
}

# ==============================================================================
#  1. PACMAN OPTIMIZATION & OFFICIAL PACKAGES
# ==============================================================================
install_packages() {
  log "Optimizing pacman & installing official packages..."
  backup_if_exists /etc/pacman.conf

  sudo sed -i 's/^#Color/Color/' /etc/pacman.conf
  sudo sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 10/' /etc/pacman.conf
  sudo sed -i 's/^#VerbosePkgLists/VerbosePkgLists/' /etc/pacman.conf

  local CORE_PKGS=(
    # Wayland / Sway & auto-tiling
    sway swaybg swaylock sway-contrib autotiling-rs xorg-xwayland
    xdg-desktop-portal xdg-desktop-portal-wlr xdg-desktop-portal-gtk
    # Terminal, launcher, screenshots, clipboard, utilities
    foot fuzzel grim slurp wl-clipboard jq
    brightnessctl lxsession
    # Audio (PipeWire + pactl)
    pipewire pipewire-pulse pipewire-alsa wireplumber libpulse
    # Networking & TUI display manager
    iwd iw wireless-regdb ly
    # Core apps & fonts
    thunar tumbler gvfs firefox nano curl
    ttf-jetbrains-mono noto-fonts
  )

  sudo pacman -Syu --needed --noconfirm "${CORE_PKGS[@]}"

  if [[ $WITH_EXTRAS -eq 1 ]]; then
    sub "Installing optional extras (LibreOffice)..."
    sudo pacman -S --needed --noconfirm libreoffice-fresh
  fi

  if [[ $WITH_IME -eq 1 ]]; then
    sub "Installing optional IME (fcitx5)..."
    sudo pacman -S --needed --noconfirm fcitx5 fcitx5-gtk fcitx5-qt
  fi
}

# ==============================================================================
#  2. CPU MAXIMUM PERFORMANCE (ZERO-DAEMON OVERHEAD)
# ==============================================================================
configure_cpu() {
  log "Locking CPU to maximum performance & disabling tuned bloat..."

  sudo systemctl disable --now tuned.service tuned-ppd.service 2>/dev/null || true

  echo 'w /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor - - - - performance' \
    | sudo tee /etc/tmpfiles.d/cpu-performance.conf >/dev/null

  sudo systemd-tmpfiles --create /etc/tmpfiles.d/cpu-performance.conf 2>/dev/null || true
  if ls /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null 2>&1; then
    echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null 2>&1 || true
  fi
  sub "All CPU cores locked to performance via systemd-tmpfiles."
}

# ==============================================================================
#  3. LOW-LATENCY NETWORKING (iwd, systemd-resolved, networkd, TCP BBR)
# ==============================================================================
configure_network() {
  log "Applying low-latency Wi-Fi, DNS, and TCP BBR tweaks..."

  # iwd: disable power save
  backup_if_exists /etc/iwd/main.conf
  sudo mkdir -p /etc/iwd
  local iwd_old=""
  [[ -f /etc/iwd/main.conf ]] && iwd_old="$(cat /etc/iwd/main.conf)"

  cat << 'EOF' | sudo tee /etc/iwd/main.conf >/dev/null
[General]
EnableNetworkConfiguration=false

[DriverQuirks]
PowerSaveDisable=*

EOF
  local iwd_new
  iwd_new="$(cat /etc/iwd/main.conf)"

  # systemd-resolved: Cloudflare + Google DNS
  sudo mkdir -p /etc/systemd/resolved.conf.d
  cat << 'EOF' | sudo tee /etc/systemd/resolved.conf.d/dns.conf >/dev/null
[Resolve]
DNS=1.1.1.1 8.8.8.8
FallbackDNS=1.0.0.1 8.8.4.4
EOF

  # systemd-networkd: block router DHCP/RA DNS overrides
  backup_if_exists /etc/systemd/network/20-wlan.network
  sudo mkdir -p /etc/systemd/network
  cat << 'EOF' | sudo tee /etc/systemd/network/20-wlan.network >/dev/null
[Match]
Type=wlan

[Link]
RequiredForOnline=routable

[Network]
DHCP=yes
MulticastDNS=yes

[DHCPv4]
UseDNS=false
RouteMetric=600

[DHCPv6]
UseDNS=false

[IPv6AcceptRA]
UseDNS=false
RouteMetric=600
EOF

  # TCP BBR congestion control
  cat << 'EOF' | sudo tee /etc/sysctl.d/99-bbr.conf >/dev/null
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF

  sudo sysctl --system >/dev/null 2>&1 || true
  sudo ln -sf ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  sudo systemctl enable iwd.service systemd-networkd.service systemd-resolved.service 2>/dev/null || true
  sudo systemctl restart systemd-networkd.service systemd-resolved.service 2>/dev/null || true

  if [[ "$iwd_old" != "$iwd_new" ]]; then
    sudo systemctl restart iwd.service 2>/dev/null || true
  fi
  sub "Configured iwd, Cloudflare/Google DNS (router DNS blocked), and TCP BBR."

  # RTL8822CE throughput fix (disable deep LPS and PCIe ASPM)
  cat << 'EOF' | sudo tee /etc/modprobe.d/rtw88.conf >/dev/null
options rtw88_core disable_lps_deep=y
options rtw88_pci disable_aspm=y
EOF

  # Unlock India (IN) Wi-Fi regulatory domain
  if [[ -f /etc/conf.d/wireless-regdom ]]; then
    sudo sed -i 's/^#WIRELESS_REGDOM="IN"/WIRELESS_REGDOM="IN"/' /etc/conf.d/wireless-regdom
  fi
  sudo iw reg set IN 2>/dev/null || true
}

# ==============================================================================
#  4. LID-CLOSE STAY AWAKE (systemd-logind)
# ==============================================================================
configure_lid() {
  log "Disabling sleep on lid close..."

  sudo mkdir -p /etc/systemd/logind.conf.d
  cat << 'EOF' | sudo tee /etc/systemd/logind.conf.d/99-ignore-lid.conf >/dev/null
[Login]
HandleLidSwitch=ignore
HandleLidSwitchExternalPower=ignore
HandleLidSwitchDocked=ignore
EOF

  # Reload safely (never restart inside an active Wayland session)
  sudo systemctl reload systemd-logind 2>/dev/null || true
  sub "Lid-close suspend disabled via /etc/systemd/logind.conf.d/99-ignore-lid.conf."
}

# ==============================================================================
#  5. SWAY CONFIG + ZERO-BLOAT AMOLED STATUS BAR
# ==============================================================================
configure_sway() {
  log "Writing clean Sway config & lightweight AMOLED status bar..."

  backup_if_exists "$HOME/.config/sway/config"
  mkdir -p "$HOME/.config/sway" "$HOME/.local/bin" "$HOME/Pictures/Screenshots"

  # Auto-detect internal panel name (defaults to eDP-1)
  local PANEL="eDP-1"
  if command -v swaymsg >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && [[ -n "${SWAYSOCK:-}" ]]; then
    local detected
    detected="$(swaymsg -t get_outputs 2>/dev/null | jq -r '.[].name | select(startswith("eDP"))' | head -n 1 || true)"
    [[ -n "$detected" ]] && PANEL="$detected"
  fi

  local IME_LINE="# (fcitx5 disabled for zero RAM bloat — rerun with --with-ime to enable)"
  [[ $WITH_IME -eq 1 ]] && IME_LINE="exec fcitx5 -d"

  # Ultra-lightweight status bar script (~0% CPU, zero Waybar bloat)
  cat << 'EOF' > "$HOME/.local/bin/sway-status"
#!/usr/bin/env bash
while true; do
  bat=""
  for b in /sys/class/power_supply/BAT*; do
    if [[ -f "$b/capacity" ]]; then
      cap="$(<"$b/capacity")"
      st=""
      [[ -f "$b/status" ]] && st="$(<"$b/status")"
      [[ "$st" == "Charging" ]] && bat="BAT +${cap}% | " || bat="BAT ${cap}% | "
      break
    fi
  done

  vol=""
  if command -v pactl >/dev/null 2>&1; then
    mute="$(pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null | awk '{print $2}' || true)"
    if [[ "$mute" == "yes" ]]; then
      vol="VOL MUTE | "
    else
      v="$(pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null | grep -oE '[0-9]+%' | head -n 1 || true)"
      [[ -n "$v" ]] && vol="VOL ${v} | "
    fi
  fi

  printf '%s%s%s\n' "$vol" "$bat" "$(date +'%d-%m-%Y %H:%M:%S')"
  sleep 1
done
EOF
  chmod +x "$HOME/.local/bin/sway-status"

  # Main Sway Config
  cat << 'EOF' > "$HOME/.config/sway/config"
### Variables
set $mod Mod4
set $left h
set $down j
set $up k
set $right l
set $term foot
set $menu fuzzel

# Load system drop-ins first so user AMOLED overrides below always win
include /etc/sway/config-vars.d/*
include /etc/sway/config.d/*

### Output & Pure AMOLED Background
output * bg #000000 solid_color
#output * bg /home/tren/Pictures/Wallpaper/3.jpg fill #000000

### Lid Switch (screen off when closed, laptop stays awake)
bindswitch --reload --locked lid:on  output __PANEL__ power off
bindswitch --reload --locked lid:off output __PANEL__ power on

### Input Configuration
input "type:touchpad" {
    tap enabled
}

input "12994:102:2.4G_Wireless_Mouse" {
    accel_profile "adaptive"
    pointer_accel 0.6
}

### Core Key Bindings
bindsym $mod+Return exec $term
bindsym $mod+d exec $menu
bindsym $mod+q kill
bindsym $mod+Shift+c reload
bindsym $mod+Shift+e exec swaynag -t warning -m 'Exit Sway session?' -B 'Yes, exit sway' 'swaymsg exit'
floating_modifier $mod normal

### App Shortcuts
bindsym $mod+b exec firefox
bindsym $mod+e exec thunar
bindsym $mod+z exec foot -e nano
bindsym $mod+x exec libreoffice
bindsym Alt+Tab workspace next
bindsym Alt+Shift+Tab workspace prev

### Focus & Window Movement
bindsym $mod+$left focus left
bindsym $mod+$down focus down
bindsym $mod+$up focus up
bindsym $mod+$right focus right
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right

bindsym $mod+Shift+$left move left
bindsym $mod+Shift+$down move down
bindsym $mod+Shift+$up move up
bindsym $mod+Shift+$right move right
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

### Workspaces
bindsym $mod+1 workspace number 1
bindsym $mod+2 workspace number 2
bindsym $mod+3 workspace number 3
bindsym $mod+4 workspace number 4
bindsym $mod+5 workspace number 5
bindsym $mod+6 workspace number 6
bindsym $mod+7 workspace number 7
bindsym $mod+8 workspace number 8
bindsym $mod+9 workspace number 9
bindsym $mod+0 workspace number 10

bindsym $mod+Shift+1 move container to workspace number 1
bindsym $mod+Shift+2 move container to workspace number 2
bindsym $mod+Shift+3 move container to workspace number 3
bindsym $mod+Shift+4 move container to workspace number 4
bindsym $mod+Shift+5 move container to workspace number 5
bindsym $mod+Shift+6 move container to workspace number 6
bindsym $mod+Shift+7 move container to workspace number 7
bindsym $mod+Shift+8 move container to workspace number 8
bindsym $mod+Shift+9 move container to workspace number 9
bindsym $mod+Shift+0 move container to workspace number 10

### Layout & Scratchpad
bindsym $mod+Shift+b splith
bindsym $mod+v splitv
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+Tab layout toggle split
bindsym $mod+f fullscreen
bindsym $mod+Shift+space floating toggle
bindsym $mod+space focus mode_toggle
bindsym $mod+a focus parent
bindsym $mod+Shift+minus move scratchpad
bindsym $mod+minus scratchpad show

### Resize Mode
mode "resize" {
    bindsym $left  resize shrink width 10px
    bindsym $down  resize grow height 10px
    bindsym $up    resize shrink height 10px
    bindsym $right resize grow width 10px
    bindsym Left   resize shrink width 10px
    bindsym Down   resize grow height 10px
    bindsym Up     resize shrink height 10px
    bindsym Right  resize grow width 10px
    bindsym Return mode "default"
    bindsym Escape mode "default"
}
bindsym $mod+r mode "resize"

### Safe Lock & Power Mode
bindsym $mod+Escape exec swaylock -f -c 000000

mode "power: [l]ock [s]uspend [r]eboot [p]oweroff [e]xit" {
    bindsym l exec swaylock -f -c 000000, mode "default"
    bindsym s exec systemctl suspend, mode "default"
    bindsym r exec systemctl reboot, mode "default"
    bindsym p exec systemctl poweroff, mode "default"
    bindsym e exec swaymsg exit, mode "default"
    bindsym Return mode "default"
    bindsym Escape mode "default"
}
bindsym $mod+Shift+Escape mode "power: [l]ock [s]uspend [r]eboot [p]oweroff [e]xit"

### Audio, Brightness & Screenshots
bindsym --locked XF86AudioMute        exec pactl set-sink-mute \@DEFAULT_SINK@ toggle
bindsym --locked XF86AudioLowerVolume exec pactl set-sink-volume \@DEFAULT_SINK@ -5%
bindsym --locked XF86AudioRaiseVolume exec pactl set-sink-volume \@DEFAULT_SINK@ +5%
bindsym --locked XF86AudioMicMute     exec pactl set-source-mute \@DEFAULT_SOURCE@ toggle

bindsym --locked XF86MonBrightnessDown exec brightnessctl set 5%-
bindsym --locked XF86MonBrightnessUp   exec brightnessctl set 5%+

bindsym Print            exec grimshot savecopy screen ~/Pictures/Screenshots/$(date +%Y-%m-%d_%H-%M-%S).png
bindsym Shift+Print      exec grimshot savecopy area ~/Pictures/Screenshots/$(date +%Y-%m-%d_%H-%M-%S).png
bindsym Ctrl+Shift+Print exec grimshot savecopy active ~/Pictures/Screenshots/$(date +%Y-%m-%d_%H-%M-%S).png

### Borders, Typography & Pure AMOLED Window Colors
font pango:JetBrains Mono 10
default_border pixel 2
default_floating_border pixel 2

# class                 border  backgrd text    indicator child_border
client.focused          #555555 #000000 #ffffff #555555   #555555
client.focused_inactive #000000 #000000 #888888 #000000   #000000
client.unfocused        #000000 #000000 #888888 #000000   #000000
client.urgent           #cc0000 #000000 #ffffff #cc0000   #cc0000
client.placeholder      #000000 #000000 #ffffff #000000   #000000
client.background       #000000

### Top AMOLED Bar (Borderless Workspace Numbers)
bar {
    position top
    font pango:JetBrains Mono 10
    status_command ~/.local/bin/sway-status
    colors {
        statusline         #ffffff
        background         #000000
        separator          #333333
        focused_workspace  #000000 #000000 #ffffff
        active_workspace   #000000 #000000 #aaaaaa
        inactive_workspace #000000 #000000 #555555
        urgent_workspace   #000000 #000000 #ff3333
    }
}

### Autostart
exec autotiling-rs
exec /usr/bin/lxpolkit
__IME_LINE__
EOF

  sed -i "s/__PANEL__/${PANEL}/g" "$HOME/.config/sway/config"
  sed -i "s|__IME_LINE__|${IME_LINE}|g" "$HOME/.config/sway/config"
  sub "Sway config installed (panel: ${PANEL}, launcher: fuzzel)."
}

# ==============================================================================
#  6. FUZZEL, FOOT TERMINAL & GTK3/GTK4 PURE AMOLED (#000000) THEMING
# ==============================================================================
configure_themes() {
  log "Applying pure AMOLED (#000000) theme to Fuzzel, Foot, Thunar & GTK3/GTK4..."

  # Fuzzel launcher (pure black + dark grey highlight)
  backup_if_exists "$HOME/.config/fuzzel/fuzzel.ini"
  mkdir -p "$HOME/.config/fuzzel"
  cat << 'EOF' > "$HOME/.config/fuzzel/fuzzel.ini"
[main]
font=JetBrains Mono:size=10
prompt="> "
icons-enabled=no
lines=12
width=40
horizontal-pad=14
vertical-pad=10
inner-pad=6

[colors]
background=000000ff
text=ccccccff
prompt=888888ff
placeholder=555555ff
input=ffffffff
match=ffffffff
selection=333333ff
selection-text=ffffffff
selection-match=ffffffff
border=333333ff

[border]
width=1
radius=0
EOF

  # Foot terminal
  backup_if_exists "$HOME/.config/foot/foot.ini"
  mkdir -p "$HOME/.config/foot"
  cat << 'EOF' > "$HOME/.config/foot/foot.ini"
[main]
font=JetBrains Mono:size=12
pad=8x8

[cursor]
style=beam

[colors-dark]
cursor=000000 ffffff
background=000000
foreground=e5e5e5
selection-background=444444
selection-foreground=ffffff
regular0=000000
regular1=cc241d
regular2=5cb85c
regular3=e5c07b
regular4=3b82f6
regular5=b16286
regular6=1793d1
regular7=cccccc
bright0=555555
bright1=ff4444
bright2=7ed97e
bright3=f0d58c
bright4=60a5fa
bright5=d3869b
bright6=38bdf8
bright7=ffffff
EOF

  # GTK3 & GTK4 Pure Black + Dark Grey (#444444) Highlights
  local GTK_CSS
  read -r -d '' GTK_CSS << 'EOF' || true
@define-color theme_bg_color #000000;
@define-color theme_base_color #000000;
@define-color theme_fg_color #e5e5e5;
@define-color theme_text_color #e5e5e5;
@define-color theme_selected_bg_color #444444;
@define-color theme_selected_fg_color #ffffff;
@define-color borders #222222;

window, dialog, headerbar, menubar, toolbar, statusbar,
.background, .view, textview text, treeview.view,
placessidebar, paned, scrolledwindow, list, listbox,
popover, menu, .thunar, .thunar .sidebar, .thunar .standard-view {
    background-color: #000000;
    color: #e5e5e5;
}

*:selected,
treeview.view:selected,
treeview.view:selected:focus,
row:selected,
menu menuitem:hover,
popover modelbutton:hover {
    background-color: #444444;
    color: #ffffff;
}

entry, button {
    background-color: #0d0d0d;
    color: #e5e5e5;
    border-color: #2a2a2a;
}

button:hover {
    background-color: #222222;
}
EOF

  for ver in gtk-3.0 gtk-4.0; do
    backup_if_exists "$HOME/.config/$ver/settings.ini"
    backup_if_exists "$HOME/.config/$ver/gtk.css"
    mkdir -p "$HOME/.config/$ver"

    cat << 'EOF' > "$HOME/.config/$ver/settings.ini"
[Settings]
gtk-application-prefer-dark-theme=1
gtk-font-name=JetBrains Mono 10
EOF
    printf '%s\n' "$GTK_CSS" > "$HOME/.config/$ver/gtk.css"
  done

  if command -v gsettings >/dev/null 2>&1; then
    gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark' 2>/dev/null || true
  fi
  sub "Fuzzel, Foot, and GTK3/GTK4 pure #000000 themes written."
}

# ==============================================================================
#  7. FIREFOX HARDENED + AMOLED LOCK (PRESERVES EXISTING BACKUP IF PRESENT)
# ==============================================================================
configure_firefox() {
  log "Configuring Firefox policies, Betterfox & AMOLED #000000 CSS..."

  sudo mkdir -p /etc/firefox/policies
  cat << 'EOF' | sudo tee /etc/firefox/policies/policies.json >/dev/null
{
  "policies": {
    "DisableProfileRefresh": true,
    "DisableRemoteImprovements": true,
    "Preferences": {
      "toolkit.legacyUserProfileCustomizations.stylesheets": {
        "Value": true,
        "Status": "user"
      }
    }
  }
}
EOF

  local FF_BACKUP="$HOME/.local/share/firefox-theme-backup"
  mkdir -p "$FF_BACKUP/chrome"

  if [[ ! -f "$FF_BACKUP/chrome/userChrome.css" ]]; then
    cat << 'EOF' > "$FF_BACKUP/chrome/userChrome.css"
:root {
  --toolbar-bgcolor: #000000 !important;
  --lwt-accent-color: #000000 !important;
  --toolbar-field-background-color: #000000 !important;
  --toolbar-field-focus-background-color: #000000 !important;
  --toolbar-field-border-color: #333333 !important;
  --toolbar-field-focus-border-color: #555555 !important;
  --urlbar-box-bgcolor: #000000 !important;
  --arrowpanel-background: #000000 !important;
  --arrowpanel-border-color: #333333 !important;
  --arrowpanel-color: #e5e5e5 !important;
  --tab-selected-bgcolor: #1a1a1a !important;
  --focus-outline-color: #555555 !important;
}
#navigator-toolbox, #TabsToolbar, #nav-bar, #PersonalToolbar,
#urlbar-background, .urlbarView, menupopup, panel {
  background-color: #000000 !important;
  color: #e5e5e5 !important;
}
#urlbar[focused="true"] > #urlbar-background {
  border: 1px solid #555555 !important;
  outline: none !important;
}
EOF
  fi

  if [[ ! -f "$FF_BACKUP/chrome/userContent.css" ]]; then
    cat << 'EOF' > "$FF_BACKUP/chrome/userContent.css"
@-moz-document url("about:blank"), url("about:newtab"), url("about:home"), url("about:privatebrowsing") {
  html, body {
    background-color: #000000 !important;
    color: #e5e5e5 !important;
  }
}
EOF
  fi

  if [[ ! -f "$FF_BACKUP/user.js" ]]; then
    sub "Fetching Betterfox user.js..."
    if ! curl -fsSL "https://raw.githubusercontent.com/yokoffing/Betterfox/main/user.js" -o "$FF_BACKUP/user.js"; then
      warn "Could not fetch Betterfox online; writing lean local user.js instead."
      : > "$FF_BACKUP/user.js"
    fi
    cat << 'EOF' >> "$FF_BACKUP/user.js"

// === Custom AMOLED & Privacy Overrides (No Search History, Keep Sessions) ===
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
user_pref("ui.systemUsesDarkTheme", 1);
user_pref("browser.urlbar.suggest.history", false);
user_pref("browser.urlbar.suggest.searches", false);
user_pref("browser.formfill.enable", false);
user_pref("places.history.enabled", false);
user_pref("network.cookie.lifetimePolicy", 0);
user_pref("privacy.sanitize.sanitizeOnShutdown", false);
EOF
  else
    sub "Found existing ~/.local/share/firefox-theme-backup — preserving your exact files."
  fi

  local FF_PROFILE=""
  for base in "$HOME/.config/mozilla/firefox" "$HOME/.mozilla/firefox"; do
    if [[ -d "$base" ]]; then
      FF_PROFILE="$(find "$base" -maxdepth 1 -type d -name '*.default-release' 2>/dev/null | head -n 1 || true)"
      [[ -n "$FF_PROFILE" ]] && break
    fi
  done

  if [[ -n "$FF_PROFILE" ]]; then
    sudo chattr -i \
      "$FF_PROFILE/user.js" \
      "$FF_PROFILE/chrome/userChrome.css" \
      "$FF_PROFILE/chrome/userContent.css" 2>/dev/null || true

    mkdir -p "$FF_PROFILE/chrome"
    cp -f "$FF_BACKUP/user.js" "$FF_PROFILE/user.js"
    cp -f "$FF_BACKUP/chrome/userChrome.css" "$FF_PROFILE/chrome/userChrome.css"
    cp -f "$FF_BACKUP/chrome/userContent.css" "$FF_PROFILE/chrome/userContent.css"

    if [[ $LOCK_FIREFOX -eq 1 ]]; then
      sudo chattr +i \
        "$FF_PROFILE/user.js" \
        "$FF_PROFILE/chrome/userChrome.css" \
        "$FF_PROFILE/chrome/userContent.css"
      sub "Applied & write-locked (chattr +i) Firefox files in $FF_PROFILE."
    else
      sub "Applied Firefox AMOLED theme to $FF_PROFILE."
    fi
  else
    sub "No Firefox profile yet. Launch Firefox once, close it, then re-run with --configs-only."
  fi
}

# ==============================================================================
#  8. SERVICES, GROUPS & FINAL VERIFICATION AUDIT
# ==============================================================================
configure_services() {
  log "Enabling display manager, audio services & hardware groups..."

  sudo usermod -aG video "$USER" 2>/dev/null || true

  if systemctl list-unit-files ly@.service >/dev/null 2>&1; then
    sudo systemctl disable getty@tty1.service 2>/dev/null || true
    sudo systemctl enable ly@tty1.service 2>/dev/null || true
  elif systemctl list-unit-files ly.service >/dev/null 2>&1; then
    sudo systemctl enable ly.service 2>/dev/null || true
  fi

  systemctl --user enable --now pipewire.service pipewire-pulse.service wireplumber.service 2>/dev/null || true
}

run_audit() {
  log "Running post-install verification audit..."
  printf "\n"

  if command -v sway >/dev/null 2>&1; then
    if sway -C >/dev/null 2>&1; then
      sub "Sway config syntax:     OK"
    else
      warn "Sway config syntax check reported an issue — run 'sway -C' to inspect."
    fi
  fi

  local gov tuned_st cc dns lid
  gov="$(head -n 1 /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)"
  tuned_st="$(systemctl is-active tuned.service 2>/dev/null || true)"
  tuned_st="${tuned_st:-inactive}"
  cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)"
  dns="$(resolvectl status 2>/dev/null | awk '/Current DNS Server:/{if(!d) d=$NF} END{print (d ? d : "unknown")}' || true)"
  lid="$(systemd-analyze cat-config systemd/logind.conf 2>/dev/null | grep -E '^HandleLidSwitch=' | tail -n 1 || echo unset)"

  sub "CPU governor:           ${gov}"
  sub "tuned daemon:           ${tuned_st}"
  sub "TCP congestion control: ${cc}"
  sub "Active DNS server:      ${dns}"
  sub "Lid-close policy:       ${lid}"

  printf "\n${C_BOLD}${C_WHT}==============================================================${C_RST}\n"
  printf "${C_RED}  TRENARCH COMPLETE.${C_RST} Backups saved in: ${C_GRY}%s${C_RST}\n" "$BACKUP_DIR"
  printf "${C_BOLD}${C_WHT}==============================================================${C_RST}\n"
  printf "${C_GRY}Manual boot-level reminders (only needed on a fresh disk install):\n"
  printf "  1. Add 'loglevel=2' to /etc/kernel/cmdline alongside your new root=UUID.\n"
  printf "  2. Clean GRUB entries via /etc/grub.d/40_custom + chmod -x unused scripts.\n"
  printf "  3. Reload Sway (Super+Shift+C) to load the updated config live.${C_RST}\n\n"
}

# --- Main Execution -----------------------------------------------------------
main() {
  printf "\n${C_BOLD}${C_RED}  TRENARCH // SWAY RICE${C_RST}\n\n"
  [[ $CONFIGS_ONLY -eq 0 ]] && install_packages
  configure_cpu
  configure_network
  configure_lid
  configure_sway
  configure_themes
  configure_firefox
  configure_services
  run_audit
}

main "$@"
