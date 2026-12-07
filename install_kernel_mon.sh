#!/bin/bash
# Opt-in local Kbuild installer for upm_mon.ko (Compute Module 5, 4KB).
set -euo pipefail

readonly KERNEL_COMMIT="a1073743767f"
readonly TESTED_KVER="6.12.62-v8+"
readonly KERNEL_TARBALL=\
"https://github.com/raspberrypi/linux/archive/${KERNEL_COMMIT}.tar.gz"
readonly MIN_FREE_MB=2500
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NO_START="false"
PREPARE_ONLY="false"
KDIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --no-start) NO_START="true"; shift ;;
    --prepare-only) PREPARE_ONLY="true"; shift ;;
    --kdir)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        echo "ERROR: --kdir requires a directory argument."
        exit 1
      fi
      KDIR="$2"
      shift 2
      ;;
    *)
      echo "ERROR: Unknown option: $1"
      exit 1
      ;;
  esac
done

if [ "$EUID" -ne 0 ]; then
  echo "Please run as root (sudo bash install_kernel_mon.sh)"
  exit 1
fi

if [ ! -f /proc/device-tree/model ]; then
  echo "ERROR: Cannot read /proc/device-tree/model."
  exit 1
fi
MODEL_NAME=$(tr -d '\0' < /proc/device-tree/model)
if [[ "$MODEL_NAME" != *"Compute Module 5"* ]]; then
  echo "ERROR: upm_mon.ko is exclusively for Compute Module 5."
  exit 1
fi

PAGE_SIZE=$(getconf PAGESIZE)
if [ "$PAGE_SIZE" -ne 4096 ]; then
  echo "ERROR: 4KB page size kernel (kernel8.img) required (got $PAGE_SIZE)."
  exit 1
fi

OWNER_USER="${SUDO_USER:-root}"
USER_HOME="$HOME"
if [ "$OWNER_USER" != "root" ]; then
  USER_HOME=$(getent passwd "$OWNER_USER" | cut -d: -f6)
fi
KVER=$(uname -r)
MOD_DST="/lib/modules/${KVER}/extra/upm_mon.ko"
if [ -z "$KDIR" ]; then
  KDIR="${USER_HOME}/kernel-src/linux-${KVER}"
fi
KDIR_NORM=$(realpath -m "$KDIR" 2>/dev/null || printf '%s' "${KDIR%/}")
USER_HOME_NORM=$(realpath -m "$USER_HOME" 2>/dev/null \
  || printf '%s' "${USER_HOME%/}")
SCRIPT_DIR_NORM=$(realpath -m "$SCRIPT_DIR" 2>/dev/null \
  || printf '%s' "${SCRIPT_DIR%/}")

USE_OWNER_FOR_KDIR="false"
if [ "$OWNER_USER" != "root" ] \
  && [[ "$KDIR_NORM" == "${USER_HOME_NORM}/"* ]]; then
  USE_OWNER_FOR_KDIR="true"
fi

ABORT_HANDLED="false"
IN_PREPARE="false"
SERVICES_STOPPED="false"
INSTALL_DIRTY="false"
POWER_WAS_ACTIVE="false"
BATT_WAS_ACTIVE="false"

run_for_kdir() {
  if [ "$USE_OWNER_FOR_KDIR" = "true" ]; then
    sudo -u "$OWNER_USER" "$@"
  else
    "$@"
  fi
}

restore_services() {
  if [ "${POWER_WAS_ACTIVE:-false}" = "true" ]; then
    systemctl start upm_power_key_monitor.service 2>/dev/null || true
  fi
  if [ "${BATT_WAS_ACTIVE:-false}" = "true" ]; then
    systemctl start upm_batt_monitor.service 2>/dev/null || true
  fi
}

rollback_kmon() {
  set +e
  modprobe -r upm_mon 2>/dev/null || true
  rm -f "$MOD_DST" /var/lib/upm/kernel_mon.state \
    /var/lib/upm/kernel_mon.state.tmp.* /opt/upm/upm-mon.version
  depmod -a 2>/dev/null || true
  restore_services
}

handle_abort() {
  local sig="$1"
  set +e
  trap '' SIGINT SIGTERM
  [ "${ABORT_HANDLED:-false}" = "true" ] && return
  ABORT_HANDLED="true"
  echo ""
  echo "WARN: Interrupted by ${sig}; cleaning up..."
  if [ "${IN_PREPARE:-false}" = "true" ] && [ -n "${KDIR_NORM:-}" ]; then
    run_for_kdir rm -rf "$KDIR_NORM" 2>/dev/null || true
  fi
  if [ "${INSTALL_DIRTY:-false}" = "true" ]; then
    rollback_kmon
  elif [ "${SERVICES_STOPPED:-false}" = "true" ]; then
    restore_services
  fi
}
trap 'handle_abort SIGINT; exit 130' SIGINT
trap 'handle_abort SIGTERM; exit 143' SIGTERM

validate_kdir_for_rm() {
  if [[ "$KDIR_NORM" != /*/* ]]; then
    echo "ERROR: Refusing to clean top-level/relative --kdir: ${KDIR_NORM}"
    exit 1
  fi
  if [ "$KDIR_NORM" = "$USER_HOME_NORM" ] \
    || [ "$KDIR_NORM" = "$SCRIPT_DIR_NORM" ] \
    || [[ "$USER_HOME_NORM" == "${KDIR_NORM}/"* ]] \
    || [[ "$SCRIPT_DIR_NORM" == "${KDIR_NORM}/"* ]]; then
    echo "ERROR: Refusing to clean unsafe --kdir path: ${KDIR_NORM}"
    exit 1
  fi
}

check_free_space() {
  local probe_dir="$KDIR_NORM"
  while [ ! -d "$probe_dir" ] && [ "$probe_dir" != "/" ]; do
    probe_dir=$(dirname "$probe_dir")
  done
  local avail_mb
  avail_mb=$(df -Pm "$probe_dir" 2>/dev/null \
    | awk 'NR==2 {print $4}' || true)
  if [[ "$avail_mb" =~ ^[0-9]+$ ]] && [ "$avail_mb" -lt "$MIN_FREE_MB" ]; then
    echo "ERROR: Need >= ${MIN_FREE_MB}MB free at ${probe_dir} (${avail_mb}MB)."
    exit 1
  fi
}

kdir_ready() {
  [ -f "${KDIR_NORM}/Makefile" ] \
    && [ -f "${KDIR_NORM}/include/linux/mfd/axp20x.h" ] \
    && [ -f "${KDIR_NORM}/include/generated/utsrelease.h" ]
}

if ! kdir_ready; then
  echo "Prepared kernel source missing at ${KDIR_NORM}."
  if [ "$KVER" != "$TESTED_KVER" ]; then
    echo "ERROR: Built-in commit ${KERNEL_COMMIT} targets ${TESTED_KVER}."
    echo "Running kernel is ${KVER}; prepare matching source and pass --kdir."
    exit 1
  fi
  ans=""
  read -r -p "Download & prepare kernel src (~234MB) now? [y/N] " ans || true
  if [[ ! "$ans" =~ ^[Yy]$ ]]; then
    echo "WARN: Kernel source not prepared; staying in userspace mode."
    exit 1
  fi
  if [ ! -f "/boot/config-${KVER}" ]; then
    echo "ERROR: Missing /boot/config-${KVER}."
    exit 1
  fi
  validate_kdir_for_rm
  if [ -d "$KDIR_NORM" ]; then
    non_empty=$(find "$KDIR_NORM" -mindepth 1 -maxdepth 1 -print -quit \
      2>/dev/null || true)
    if [ -n "$non_empty" ]; then
      echo "WARN: Directory ${KDIR_NORM} already exists and is not empty."
      confirm_rm=""
      read -r -p "Delete ALL contents of ${KDIR_NORM}? [y/N] " \
        confirm_rm || true
      if [[ ! "$confirm_rm" =~ ^[Yy]$ ]]; then
        echo "WARN: Aborted to protect existing directory."
        exit 1
      fi
    fi
  fi
  check_free_space
  if ! command -v gcc >/dev/null 2>&1 || ! command -v make >/dev/null 2>&1 \
    || ! command -v curl >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1 \
    || ! command -v bc >/dev/null 2>&1 || ! command -v bison >/dev/null 2>&1 \
    || ! command -v flex >/dev/null 2>&1 \
    || ! command -v readelf >/dev/null 2>&1 \
    || [ ! -f /usr/include/openssl/ssl.h ]; then
    echo "Installing build-essential curl bc bison flex libssl-dev binutils..."
    apt-get update
    apt-get install -y build-essential curl bc bison flex libssl-dev binutils
  fi
  IN_PREPARE="true"
  run_for_kdir rm -rf "$KDIR_NORM"
  run_for_kdir mkdir -p "$KDIR_NORM"
  # shellcheck disable=SC2016
  if ! run_for_kdir bash -c \
    'set -euo pipefail; curl -fL "$1" | tar -xz --strip-components=1 -C "$2"' \
    _ "$KERNEL_TARBALL" "$KDIR_NORM"; then
    run_for_kdir rm -rf "$KDIR_NORM" 2>/dev/null || true
    IN_PREPARE="false"
    echo "ERROR: Failed to download/extract kernel source."
    exit 1
  fi
  prepare_ok="true"
  run_for_kdir make -C "$KDIR_NORM" ARCH=arm64 mrproper || prepare_ok="false"
  if [ "$prepare_ok" = "true" ]; then
    run_for_kdir cp "/boot/config-${KVER}" "${KDIR_NORM}/.config" \
      || prepare_ok="false"
  fi
  if [ "$prepare_ok" = "true" ] && [[ "$KVER" == *"+" ]]; then
    local_ver=$(sed -n 's/^CONFIG_LOCALVERSION="\(.*\)"$/\1/p' \
      "${KDIR_NORM}/.config")
    if [[ "$local_ver" != *"+" ]]; then
      run_for_kdir "${KDIR_NORM}/scripts/config" --file "${KDIR_NORM}/.config" \
        --set-str LOCALVERSION "${local_ver}+" || prepare_ok="false"
    fi
  fi
  if [ "$prepare_ok" = "true" ]; then
    run_for_kdir make -C "$KDIR_NORM" ARCH=arm64 olddefconfig \
      || prepare_ok="false"
  fi
  if [ "$prepare_ok" = "true" ]; then
    run_for_kdir make -C "$KDIR_NORM" ARCH=arm64 -j"$(nproc)" modules_prepare \
      || prepare_ok="false"
  fi
  if [ "$prepare_ok" != "true" ]; then
    run_for_kdir rm -rf "$KDIR_NORM" 2>/dev/null || true
    IN_PREPARE="false"
    echo "ERROR: Kernel source preparation failed; cleaned ${KDIR_NORM}."
    exit 1
  fi
  IN_PREPARE="false"
fi

if ! kdir_ready; then
  echo "ERROR: Kernel source at ${KDIR_NORM} is still incomplete."
  exit 1
fi
UTS_REL=$(sed -n 's/^#define UTS_RELEASE "\(.*\)"$/\1/p' \
  "${KDIR_NORM}/include/generated/utsrelease.h")
if [ "$UTS_REL" != "$KVER" ]; then
  echo "ERROR: UTS_RELEASE '${UTS_REL}' != running '${KVER}'."
  exit 1
fi
echo "Kernel build tree ready at ${KDIR_NORM} (running: ${KVER})."
if [ "$PREPARE_ONLY" = "true" ]; then
  exit 0
fi

get_cleanup_offset() {
  local ko_file="$1"
  {
    readelf -r "$ko_file" 2>/dev/null | grep -A 5 'this_module' \
      | awk '$0 ~ /[[:space:]]cleanup_module([[:space:]]|$)/ && !found {
          sub(/^0+/, "", $1); print tolower($1); found=1
        }'
  } || true
}

verify_built_ko() {
  local ko_file="$1"
  if ! command -v readelf >/dev/null 2>&1 \
    || ! command -v modinfo >/dev/null 2>&1; then
    echo "ERROR: readelf and modinfo are required for ABI verification."
    return 1
  fi
  local ko_vm
  ko_vm=$(modinfo -F vermagic "$ko_file" 2>/dev/null || true)
  case "$ko_vm" in
    "${KVER} "*) ;;
    *)
      echo "ERROR: vermagic mismatch (got '${ko_vm}', need '${KVER}')."
      return 1
      ;;
  esac
  local exp_off="4a8"
  local ref_dir="/lib/modules/${KVER}/kernel/drivers/power/supply"
  local ref_mod="${ref_dir}/axp20x_battery"
  local ref_tmp=""
  if [ -f "${ref_mod}.ko" ]; then
    exp_off=$(get_cleanup_offset "${ref_mod}.ko")
  elif [ -f "${ref_mod}.ko.xz" ] && command -v xz >/dev/null 2>&1; then
    ref_tmp=$(mktemp)
    if xz -dc "${ref_mod}.ko.xz" > "$ref_tmp" 2>/dev/null; then
      exp_off=$(get_cleanup_offset "$ref_tmp")
    fi
    rm -f "$ref_tmp"
  fi
  if [ -z "$exp_off" ]; then
    exp_off="4a8"
  fi
  local got_off
  got_off=$(get_cleanup_offset "$ko_file")
  if [ "$got_off" != "$exp_off" ]; then
    echo "ERROR: ABI mismatch (cleanup_module 0x${got_off:-?} != 0x${exp_off})."
    return 1
  fi
  return 0
}

run_mod_make() {
  if [ "$OWNER_USER" != "root" ] \
    && sudo -u "$OWNER_USER" test -w "${SCRIPT_DIR}/kernel/upm_mon" \
    && sudo -u "$OWNER_USER" test -r "${KDIR_NORM}/Makefile"; then
    sudo -u "$OWNER_USER" make -C "${SCRIPT_DIR}/kernel/upm_mon" \
      KDIR="$KDIR_NORM" KBUILD_MODPOST_WARN=1 "$@"
  else
    make -C "${SCRIPT_DIR}/kernel/upm_mon" KDIR="$KDIR_NORM" \
      KBUILD_MODPOST_WARN=1 "$@"
  fi
}

if ! run_mod_make clean all; then
  echo "ERROR: Build failed; staying in pure userspace mode."
  exit 1
fi
if ! verify_built_ko "${SCRIPT_DIR}/kernel/upm_mon/upm_mon.ko"; then
  echo "ERROR: Built module failed ABI verification; aborting install."
  exit 1
fi

VER=$(cat "${SCRIPT_DIR}/VERSION")
if systemctl is-active --quiet upm_power_key_monitor.service 2>/dev/null; then
  POWER_WAS_ACTIVE="true"
fi
if systemctl is-active --quiet upm_batt_monitor.service 2>/dev/null; then
  BATT_WAS_ACTIVE="true"
fi

SERVICES_STOPPED="true"
systemctl stop upm_batt_monitor.service 2>/dev/null || true
systemctl stop upm_power_key_monitor.service 2>/dev/null || true

if [ -d /sys/module/upm_mon ]; then
  if ! modprobe -r upm_mon 2>/dev/null; then
    REFCNT=$(cat /sys/module/upm_mon/refcnt 2>/dev/null || echo "?")
    echo "ERROR: upm_mon is busy (refcnt=${REFCNT}); cannot unload."
    restore_services
    exit 1
  fi
fi

INSTALL_DIRTY="true"
rm -f /var/lib/upm/kernel_mon.state

if ! { mkdir -p "/lib/modules/${KVER}/extra" /opt/upm /var/lib/upm \
  && cp "${SCRIPT_DIR}/kernel/upm_mon/upm_mon.ko" "$MOD_DST" \
  && chmod 0644 "$MOD_DST" \
  && depmod -a \
  && printf '%s\n' "$VER" > /opt/upm/upm-mon.version \
  && chmod 0644 /opt/upm/upm-mon.version; }; then
  echo "ERROR: Install failed; rolling back."
  rollback_kmon
  exit 1
fi

if ! modprobe upm_mon \
  || [ ! -r /sys/class/upm_mon/upm_mon0/api_version ] \
  || [ ! -r /sys/class/upm_mon/upm_mon0/enable ]; then
  echo "ERROR: modprobe upm_mon verification failed; rolling back."
  rollback_kmon
  exit 1
fi
INIT_EN=$(cat /sys/class/upm_mon/upm_mon0/enable 2>/dev/null || true)
if [ "$INIT_EN" != "0" ]; then
  echo "ERROR: Expected Safe-Start enable=0 (got '${INIT_EN}'); rollback."
  rollback_kmon
  exit 1
fi
if ! modprobe -r upm_mon 2>/dev/null; then
  echo "ERROR: modprobe -r upm_mon failed; rolling back."
  rollback_kmon
  exit 1
fi

STATE_TMP="/var/lib/upm/kernel_mon.state.tmp.$$"
if ! { printf 'clean_ok\n' > "$STATE_TMP" \
  && chmod 0644 "$STATE_TMP" \
  && mv -f "$STATE_TMP" /var/lib/upm/kernel_mon.state; }; then
  rm -f "$STATE_TMP" 2>/dev/null || true
  echo "ERROR: Failed to write kernel_mon.state; rolling back."
  rollback_kmon
  exit 1
fi
sync /var/lib/upm/kernel_mon.state /var/lib/upm 2>/dev/null || sync || true
INSTALL_DIRTY="false"
SERVICES_STOPPED="false"
echo "upm_mon.ko (${VER}) installed and verified."

if [ "$NO_START" != "true" ] && [ -x /usr/local/bin/upm ]; then
  local_start=""
  read -r -p "Start UPM services now? [y/N] " local_start || true
  if [[ "$local_start" =~ ^[Yy]$ ]]; then
    /usr/local/bin/upm start
  fi
fi
