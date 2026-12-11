#!/bin/bash
set -euo pipefail

# UPM Installer.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WITH_KERNEL_MON="false"
INSTALL_TRAY_UI="false"
for arg in "$@"; do
  case "$arg" in
    --with-kernel-mon) WITH_KERNEL_MON="true" ;;
    *)
      echo "ERROR: Unknown option: $arg"
      exit 1
      ;;
  esac
done

check_root() {
  if [ "$EUID" -ne 0 ]; then
    echo "Please run as root (sudo bash install.sh)"
    exit 1
  fi
}

check_hardware() {
  if [ -f "/proc/device-tree/model" ]; then
    local model_name
    model_name=$(tr -d '\0' < /proc/device-tree/model)
    if [[ "$model_name" != *"Compute Module 5"* ]]; then
      echo "ERROR: This tool is exclusively designed for the Compute Module 5."
      echo "Detected hardware: $model_name"
      echo "Installation aborted."
      exit 1
    fi
  else
    echo "ERROR: Cannot read /proc/device-tree/model. Installation aborted."
    exit 1
  fi
}

check_dependencies() {
  echo "Checking dependencies..."
  if ! command -v evtest >/dev/null 2>&1 || \
     ! command -v i2cset >/dev/null 2>&1 || \
     ! command -v inotifywait >/dev/null 2>&1 || \
     ! command -v notify-send >/dev/null 2>&1 || \
     ! command -v mako >/dev/null 2>&1
  then
    echo "Missing dependencies: evtest, i2c-tools, inotify-tools,"
    echo "mako-notifier, and/or libnotify-bin."
    local do_apt=""
    read -r -p "Do you want to install them via apt-get now? [Y/n] " \
      do_apt || true
    if [[ ! "$do_apt" =~ ^[Nn]$ ]]; then
      apt-get update
      apt-get install evtest i2c-tools inotify-tools mako-notifier libnotify-bin
    else
      echo "Skipping apt-get installation."
    fi

    if ! command -v evtest >/dev/null 2>&1 || \
       ! command -v i2cset >/dev/null 2>&1 || \
       ! command -v inotifywait >/dev/null 2>&1 || \
       ! command -v notify-send >/dev/null 2>&1 || \
       ! command -v mako >/dev/null 2>&1
    then
      echo "ERROR: Required dependencies are still missing."
      echo "Installation aborted."
      exit 1
    fi
  else
    echo "Dependencies are already installed. Skipping apt-get."
  fi
}

# ==============================================================================
# check_device_locks
#
# Checks if the axp221-pek input device is locked by an existing process.
# If locked by our known service, prompts the user to stop the service.
# If locked by an unknown program, aborts the installation.
#
# Globals:
#   None
# Arguments:
#   None
# Outputs:
#   Writes status, warnings, or error messages to stdout.
# Returns:
#   0 on success.
#   1 on failure (e.g. unknown lock, user abort).
# ==============================================================================
check_device_locks() {
  echo "Checking for input device locks..."
  local ev_dev=""
  for dev in /dev/input/by-path/*; do
    if [[ "$dev" == *"axp221-pek"* ]]; then
      ev_dev="$dev"
      break
    fi
  done

  if [ -z "$ev_dev" ]; then
    return 0
  fi

  local out
  out=$(timeout 0.1 evtest --grab "$ev_dev" 2>&1 || true)

  if [[ "$out" != *"grabbed by another process"* ]]; then
    return 0
  fi

  if ! systemctl is-active --quiet upm_power_key_monitor.service; then
    local err_msg
    err_msg="$(date '+%Y-%m-%d %H:%M:%S') [UPM] [ERROR] "
    err_msg+="Input device is locked by an unknown program (EVIOCGRAB)."
    echo "$err_msg"
    echo "Installation aborted."
    exit 1
  fi

  echo \
    "[UPM] [WARNING] Input device is locked by upm_power_key_monitor.service."

  local do_stop=""
  read -r -p \
    "Do you want to stop the service to continue installation? [Y/n]" \
    do_stop || true

  if [[ "$do_stop" =~ ^[Nn]$ ]]; then
    echo "Installation aborted."
    exit 1
  fi

  echo "Stopping upm_power_key_monitor.service..."
  systemctl stop upm_power_key_monitor.service

  out=$(timeout 0.1 evtest --grab "$ev_dev" 2>&1 || true)
  if [[ "$out" == *"grabbed by another process"* ]]; then
    echo "ERROR: Input device is still locked. Installation aborted."
    exit 1
  fi

  echo "Service stopped and lock released. Continuing installation."
}

prompt_tray_ui() {
  INSTALL_TRAY_UI="false"
  if [ -z "${SUDO_USER:-}" ] || [ "$SUDO_USER" = "root" ]; then
    echo "WARN: No non-root SUDO_USER; skipping UPM Tray install."
    return 0
  fi
  local do_tray=""
  read -r -p "Install system tray icon (UPM Tray)? [Y/n] " \
    do_tray || true
  if [[ "$do_tray" =~ ^[Nn]$ ]]; then
    echo "Skipping UPM Tray installation."
    return 0
  fi
  if ! command -v pkexec >/dev/null 2>&1; then
    echo "WARN: pkexec not found; please install polkit/pkexec."
    echo "Skipping UPM Tray installation."
    return 0
  fi
  INSTALL_TRAY_UI="true"
}

# ==============================================================================
# install_polkit_rules
#
# Creates a Polkit rule to allow the desktop user to execute system power-off
# and reboot commands without password authentication.
#
# Globals:
#   SUDO_USER
# Arguments:
#   None
# Outputs:
#   Writes status to stdout. Creates a Polkit rule file.
# Returns:
#   0 on success.
# ==============================================================================
install_polkit_rules() {
  echo "Installing Polkit rules..."
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    cat > /etc/polkit-1/rules.d/99-upm-pishutdown.rules << EOF
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.login1.power-off") == 0 ||
        action.id.indexOf("org.freedesktop.login1.reboot") == 0) {
        if (subject.user == "${SUDO_USER}") {
            return polkit.Result.YES;
        }
    }
});
EOF
    if [ "${INSTALL_TRAY_UI:-false}" = "true" ] \
       || [ -f /usr/local/libexec/upm-ui-helper ]; then
      cat >> /etc/polkit-1/rules.d/99-upm-pishutdown.rules << EOF
polkit.addRule(function(action, subject) {
    if (action.id == "org.uconsole.upm.ui-helper" &&
        subject.user == "${SUDO_USER}" &&
        subject.local == true && subject.active == true) {
        return polkit.Result.YES;
    }
});
EOF
      install -D -o root -g root -m 0644 \
        "${SCRIPT_DIR}/polkit/org.uconsole.upm.policy" \
        /usr/share/polkit-1/actions/org.uconsole.upm.policy
    fi
    chown root:root /etc/polkit-1/rules.d/99-upm-pishutdown.rules
    chmod 0644 /etc/polkit-1/rules.d/99-upm-pishutdown.rules
  fi
}

install_files() {
  echo "Installing files..."
  mkdir -p /etc/upm
  if [ ! -f /etc/upm/upm.conf ]; then
    cp "${SCRIPT_DIR}/conf/upm.conf" /etc/upm/upm.conf
  else
    echo "Keeping existing /etc/upm/upm.conf"
    echo "(new version saved as upm.conf.new)"
    cp "${SCRIPT_DIR}/conf/upm.conf" /etc/upm/upm.conf.new
  fi
  if [ ! -f /etc/upm/profiles.conf ]; then
    cp "${SCRIPT_DIR}/conf/profiles.conf" /etc/upm/profiles.conf
  else
    echo "Keeping existing /etc/upm/profiles.conf"
  fi
  chown root:root /etc/upm /etc/upm/upm.conf /etc/upm/profiles.conf
  chmod 0755 /etc/upm
  chmod 0644 /etc/upm/upm.conf /etc/upm/profiles.conf

  mkdir -p /opt/upm/hooks
  chown root:root /opt/upm/hooks
  chmod 0755 /opt/upm/hooks
  cp "${SCRIPT_DIR}/VERSION" /opt/upm/upm.version
  local hook
  for hook in "${SCRIPT_DIR}"/src/hooks/upm_hook_*.sh; do
    local dest
    dest="/opt/upm/hooks/$(basename "$hook")"
    if [ -f "$dest" ]; then
      if ! diff -q "$hook" "$dest" >/dev/null 2>&1; then
        echo ""
        echo "Hook file differs: $(basename "$hook")"
        diff --color=auto "$dest" "$hook" 2>/dev/null \
          || true
        local do_overwrite=""
        read -r -p "Overwrite with new version? [y/N] " \
          do_overwrite || true
        if [[ ! "$do_overwrite" =~ ^[Yy]$ ]]; then
          echo "Skipped: $(basename "$hook")"
          chown root:root "$dest"
          chmod 0755 "$dest"
          continue
        fi
      fi
    fi
    cp "$hook" "$dest"
    chown root:root "$dest"
    chmod 0755 "$dest"
  done

  mkdir -p /opt/upm/lib
  rm -f /opt/upm/lib/*.sh
  local lib_file
  for lib_file in "${SCRIPT_DIR}"/src/lib/*.sh; do
    install -o root -g root -m 0644 "$lib_file" \
      "/opt/upm/lib/$(basename "$lib_file")"
  done
  chown root:root /opt/upm /opt/upm/lib
  chmod 0755 /opt/upm /opt/upm/lib
  install -o root -g root -m 0755 \
    "${SCRIPT_DIR}/src/upm-cli.sh" /usr/local/bin/upm

  rm -rf /opt/upm/menu
  if [ "${INSTALL_TRAY_UI:-false}" = "true" ]; then
    install -D -o root -g root -m 0755 \
      "${SCRIPT_DIR}/src/upm-ui-helper.sh" \
      /usr/local/libexec/upm-ui-helper
    install -D -o root -g root -m 0644 \
      "${SCRIPT_DIR}/src/i18n/en.sh" \
      /opt/upm/i18n/en.sh
    install -D -o root -g root -m 0644 \
      "${SCRIPT_DIR}/src/i18n/zh_TW.sh" \
      /opt/upm/i18n/zh_TW.sh
    chown root:root /opt/upm/i18n
    chmod 0755 /opt/upm/i18n
  fi

  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    local user_home
    user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)
    if [ -n "$user_home" ] && [ -d "$user_home" ]; then
      mkdir -p "$user_home/.local/fakebin"
      cp "${SCRIPT_DIR}/src/fakebin/grep" \
        "$user_home/.local/fakebin/grep"
      chmod +x "$user_home/.local/fakebin/grep"
      chown -R "$SUDO_USER:$SUDO_USER" \
        "$user_home/.local/fakebin"
      if [ -f "$user_home/.config/labwc/menu.xml" ] \
         && grep -q 'UPM-BEGIN' "$user_home/.config/labwc/menu.xml"; then
        echo "WARN: Legacy UPM-BEGIN entries found in"
        echo "  $user_home/.config/labwc/menu.xml (please remove)."
      fi
    fi
  fi
}

install_tray_ui() {
  [ "${INSTALL_TRAY_UI:-false}" = "true" ] || return 0
  [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ] || return 0

  echo "Building and installing UPM Tray..."
  local need_deps="false"
  if ! command -v gcc >/dev/null 2>&1 \
     || ! command -v make >/dev/null 2>&1 \
     || ! command -v pkg-config >/dev/null 2>&1 \
     || ! pkg-config --exists ayatana-appindicator3-0.1 gtk+-3.0; then
    need_deps="true"
  fi
  if [ "$need_deps" = "true" ]; then
    local do_apt=""
    echo "Missing UPM Tray build dependencies."
    read -r -p \
      "Install gcc/make/pkg-config/GTK3/AppIndicator dev? [Y/n] " \
      do_apt || true
    if [[ "$do_apt" =~ ^[Nn]$ ]]; then
      echo "Skipping UPM Tray build."
      return 0
    fi
    apt update
    apt install -y gcc make pkg-config \
      libgtk-3-dev libayatana-appindicator3-dev
  fi

  local tmp_dir
  tmp_dir=$(mktemp -d)
  trap 'rm -rf "${tmp_dir:-}"' RETURN
  make -C "${SCRIPT_DIR}/ui/upm_tray" OUT="${tmp_dir}/upm-tray"
  install -D -o root -g root -m 0755 \
    "${tmp_dir}/upm-tray" /opt/upm/upm-tray

  local user_home target_uid
  user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)
  target_uid=$(id -u "$SUDO_USER" 2>/dev/null || true)
  [ -n "$user_home" ] && [ -d "$user_home" ] || return 0
  sudo -u "$SUDO_USER" mkdir -p "$user_home/.config/systemd/user"
  install -o "$SUDO_USER" -g "$SUDO_USER" -m 0644 \
    "${SCRIPT_DIR}/systemd/upm-tray.service" \
    "$user_home/.config/systemd/user/upm-tray.service"
  sudo -u "$SUDO_USER" mkdir -p "$user_home/.config/autostart"
  install -o "$SUDO_USER" -g "$SUDO_USER" -m 0644 \
    "${SCRIPT_DIR}/systemd/upm-tray.desktop" \
    "$user_home/.config/autostart/upm-tray.desktop"

  [ -n "$target_uid" ] && [ "$target_uid" != "0" ] || return 0
  [ -S "/run/user/${target_uid}/bus" ] || return 0
  command -v loginctl >/dev/null 2>&1 || return 0
  local sid suser sstate active="false"
  while read -r sid _ suser _; do
    [ -z "${sid:-}" ] && continue
    [ "${suser:-}" = "$SUDO_USER" ] || continue
    sstate=$(loginctl show-session "$sid" -p State --value \
      2>/dev/null || true)
    if [ "$sstate" = "active" ]; then
      active="true"
      break
    fi
  done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
  [ "$active" = "true" ] || return 0
  sudo -u "$SUDO_USER" \
    XDG_RUNTIME_DIR="/run/user/${target_uid}" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${target_uid}/bus" \
    systemctl --user daemon-reload || true
  sudo -u "$SUDO_USER" \
    XDG_RUNTIME_DIR="/run/user/${target_uid}" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${target_uid}/bus" \
    systemctl --user reenable upm-tray.service || true
  sudo -u "$SUDO_USER" \
    XDG_RUNTIME_DIR="/run/user/${target_uid}" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${target_uid}/bus" \
    systemctl --user restart upm-tray.service || true
}

install_services() {
  echo "Installing systemd services..."
  cp "${SCRIPT_DIR}"/systemd/upm_*.service /etc/systemd/system/
  systemctl daemon-reload
  /usr/local/bin/upm enable
}

generate_uninstaller() {
  echo "Generating uninstaller..."
  cat > /usr/local/bin/upm-uninstall << 'EOF'
#!/bin/bash
set -euo pipefail
if [ "$EUID" -ne 0 ]; then
  echo "Please run as root (sudo upm-uninstall)"
  exit 1
fi
read -r -p "Uninstall uConsole-Power-Manager? [y/N] " do_uninst || true
if [[ ! "${do_uninst:-}" =~ ^[Yy]$ ]]; then
  echo "Uninstall cancelled."
  exit 0
fi
echo "Stopping and disabling service..."
/usr/local/bin/upm disable || true
if [ -d /sys/module/upm_mon ]; then
  if ! modprobe -r upm_mon 2>/dev/null; then
    echo "WARN: upm_mon is still in use; reboot to finish unload."
  fi
fi
rm -f /lib/modules/*/extra/upm_mon.ko*
depmod -a 2>/dev/null || true
rm -f /etc/systemd/system/upm_power_key_monitor.service
rm -f /etc/systemd/system/upm_batt_monitor.service
systemctl daemon-reload || true
echo "Removing files..."
rm -f /etc/upm/upm.conf.new
rm -f /opt/upm/upm.version /opt/upm/upm-mon.version
rm -rf /opt/upm/lib
rm -rf /opt/upm/menu
rm -rf /opt/upm/i18n
rm -f /opt/upm/upm-tray
rm -f /usr/local/libexec/upm-ui-helper
rm -f /usr/share/polkit-1/actions/org.uconsole.upm.policy
rmdir /etc/upm /opt/upm 2>/dev/null || true
echo "Preserved /etc/upm/{upm,profiles}.conf and /opt/upm/hooks."
rm -rf /var/lib/upm
rm -rf /run/upm
rm -f /var/log/upm.log
rm -f /usr/local/bin/upm
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
  USER_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)
  if [ -n "$USER_HOME" ] && [ -d "$USER_HOME" ]; then
    rm -f "$USER_HOME/.local/fakebin/grep"
    rmdir "$USER_HOME/.local/fakebin" 2>/dev/null || true
    TUID=$(id -u "$SUDO_USER" 2>/dev/null || true)
    if [ -n "$TUID" ] && [ "$TUID" != "0" ] \
       && [ -S "/run/user/${TUID}/bus" ]; then
      sudo -u "$SUDO_USER" \
        XDG_RUNTIME_DIR="/run/user/${TUID}" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${TUID}/bus" \
        systemctl --user disable --now upm-tray.service \
        2>/dev/null || true
    fi
    rm -f "$USER_HOME/.config/systemd/user/upm-tray.service"
    rm -f "$USER_HOME/.config/autostart/upm-tray.desktop"
    pkill -u "$SUDO_USER" -x upm-tray 2>/dev/null || true
  fi
else
  echo "Note: Disable and remove ~/.config/systemd/user/upm-tray.service"
  echo "and ~/.config/autostart/upm-tray.desktop manually if installed."
fi
rm -f /etc/polkit-1/rules.d/99-upm-pishutdown.rules
rm -f /usr/local/bin/upm-uninstall
echo "Uninstall complete."
EOF
  chmod +x /usr/local/bin/upm-uninstall
}

install_usm() {
  echo "Installing USM helper..."
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    local target_uid
    target_uid=$(id -u "$SUDO_USER" 2>/dev/null || true)
    if [ -n "$target_uid" ] && [ "$target_uid" != "0" ]; then
      if ! sudo -u "$SUDO_USER" \
        XDG_RUNTIME_DIR="/run/user/$target_uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$target_uid/bus" \
        bash "${SCRIPT_DIR}/install_usm.sh"; then
        echo "WARN: Optional USM installation failed; continuing."
      fi
    fi
  else
    echo "Skipping USM installation: Not running via sudo (no SUDO_USER found)."
  fi
}

prompt_start() {
  echo ""
  echo "Installation complete!"
  echo "The service is enabled to auto-start on boot."
  local do_start=""
  read -r -p "Do you want to START the service right now? [Y/n] " \
    do_start || true
  if [[ ! "$do_start" =~ ^[Nn]$ ]]; then
    echo "Starting/restarting background services..."
    /usr/local/bin/upm restart
  else
    echo "Service start skipped. (Start later by running 'upm restart')"
  fi
}

# Execute installation
check_root
check_hardware
check_dependencies
check_device_locks
prompt_tray_ui
install_polkit_rules
install_files
install_services
generate_uninstaller
install_usm
if [ "$WITH_KERNEL_MON" = "true" ]; then
  if ! bash "${SCRIPT_DIR}/install_kernel_mon.sh" --no-start; then
    echo "WARN: Optional kernel monitor install failed; userspace mode."
  fi
fi
prompt_start
install_tray_ui
