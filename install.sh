#!/bin/bash
set -euo pipefail

# UPM Installer.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WITH_KERNEL_MON="false"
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
  if [ -n "${SUDO_USER:-}" ]; then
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
  fi
}

install_files() {
  echo "Installing files..."
  mkdir -p /etc/upm
  if [ ! -f /etc/upm/upm.conf ]; then
    cp conf/upm.conf /etc/upm/upm.conf
  else
    echo "Keeping existing /etc/upm/upm.conf"
    echo "(new version saved as upm.conf.new)"
    cp conf/upm.conf /etc/upm/upm.conf.new
  fi

  mkdir -p /opt/upm/hooks
  cp VERSION /opt/upm/upm.version
  for hook in src/hooks/upm_hook_*.sh; do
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
          continue
        fi
      fi
    fi
    cp "$hook" "$dest"
    chmod +x "$dest"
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

  if [ -n "${SUDO_USER:-}" ]; then
    local user_home
    user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    mkdir -p "$user_home/.local/fakebin"
    cp src/fakebin/grep "$user_home/.local/fakebin/grep"
    chmod +x "$user_home/.local/fakebin/grep"
    chown -R "$SUDO_USER:$SUDO_USER" \
      "$user_home/.local/fakebin"
  fi
}

install_services() {
  echo "Installing systemd services..."
  cp systemd/upm_*.service /etc/systemd/system/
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
rmdir /etc/upm /opt/upm 2>/dev/null || true
echo "Preserved /etc/upm/upm.conf and /opt/upm/hooks (if present)."
rm -rf /var/lib/upm
rm -rf /run/upm
rm -f /var/log/upm.log
rm -f /usr/local/bin/upm
if [ -n "${SUDO_USER:-}" ]; then
  USER_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)
  rm -f "$USER_HOME/.local/fakebin/grep"
  rmdir "$USER_HOME/.local/fakebin" 2>/dev/null || true
fi
rm -f /etc/polkit-1/rules.d/99-upm-pishutdown.rules
rm -f /usr/local/bin/upm-uninstall
echo "Uninstall complete."
EOF
  chmod +x /usr/local/bin/upm-uninstall
}

install_usm() {
  echo "Installing USM helper..."
  if [ -n "${SUDO_USER:-}" ]; then
    local target_uid
    target_uid=$(id -u "$SUDO_USER")
    if ! sudo -u "$SUDO_USER" \
      XDG_RUNTIME_DIR="/run/user/$target_uid" \
      DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$target_uid/bus" \
      bash install_usm.sh; then
      echo "WARN: Optional USM installation failed; continuing."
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
  read -r -p "Do you want to START the service right now? [y/N] " \
    do_start || true
  if [[ "$do_start" =~ ^[Yy]$ ]]; then
    echo "Starting background service..."
    /usr/local/bin/upm start
  else
    echo "Service start skipped. (Start later by running 'upm start')"
  fi
}

# Execute installation
check_root
check_hardware
check_dependencies
check_device_locks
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
