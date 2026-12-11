# uConsole-Power-Manager Design and Architecture

[點擊此處跳轉至中文版說明](#中文版說明-traditional-chinese)

## 1. Dual-Service Architecture

This project solves the power button freezing issue on the ClockworkPi uConsole
(especially with the CM5 module). To keep the system very stable, the project is
divided into two separate background services:

1.  **Power Key Monitor (`upm_power_key_monitor.service`)**: Handles the power
    button hardware events, warning flashes, and safe shutdown.
2.  **Battery Monitor (`upm_batt_monitor.service`)**: Handles battery saving,
    external screen detection, and CPU frequency changes.

Both services are designed to be lightweight and use zero CPU polling.
An optional CM5 kernel accelerator (`upm_mon.ko`, Part 4) can be enabled for
millisecond voltage-sag throttling via controlled 3-state loading; when absent
or disabled, UPM automatically degrades to 100% pure-userspace operation.

---

## Part 1: Power Key Monitor

### 1.1 Design Concept, CM5 Takeover, and 0% CPU Usage
Old monitor tools often use a `sleep` loop to check the hardware. This wastes
CPU power. This service uses `evtest --grab` (`EVIOCGRAB`) on `axp221-pek`
piped through a FIFO in `/run/upm/`. When idle, the service sleeps at 0% CPU.

Because `evtest --grab` holds an exclusive `EVIOCGRAB` lock, installers and
interactive tests must run a `timeout 0.1 evtest --grab` pre-check and stop
`upm_power_key_monitor.service` before grabbing the input device.

**CM5 Hardware Exclusivity & AXP228 Takeover**:
Both `install.sh` and `upm_monitor_power_key()` verify `"Compute Module 5"`
in `/proc/device-tree/model`. On CM5, the default AXP228 10-second hardware
power-off fails to cut power cleanly and freezes the system. To take over in
software, the daemon uses `i2cget`/`i2cset` (bus `3`, addr `0x34`, reg `0x36`)
to back up `ORIG_I2C_VAL` and write `0x53`, disabling hardware 10s power-off.

**Critical Risk & Restoration Trap**:
While hardware power-off is disabled, there is no hardware fallback. If the
kernel panics or the daemon crashes, a physical battery pull is required.
Therefore, `upm_power_key_cleanup()` must always restore `ORIG_I2C_VAL` in
its `EXIT` trap (running with `set +e` so cleanup never aborts early).
The optional `upm_mon.ko` module never grabs `axp221-pek` (`EVIOCGRAB`) and
never touches register `0x36`, which stays solely under this daemon.

### 1.2 Logic Flow Chart

```text
[ Hardware Power Button ]
           |
  ( Waiting, 0% CPU )
           |
    +------+------+
    |             |
[ Key DOWN ]  [ Key UP ]
    |             |
Start 2s / 5s /   +-+-------------------+
10-30s timer      | (Stop timer)        |
    |             v                     v
    v       < 0.05s               0.05s - 0.7s
[ Run Hook ]      |                     |
                  v                     v
           Invalid (Ignore)     Check >1s cooldown
                                        |
                                        v
                               [ Run Short Press Hook ]
```

### 1.3 Timeline, Warning, and Safety Mechanisms
To prevent accidental data loss, the power key follows a staged timeline:
1.  **Short press (0.05-0.7s)**: After a `> 1s` cooldown, runs
    `upm_hook_short_press.sh` (includes optional USM
    `~/.local/bin/usm-cli.sh screen-switch` integration).
2.  **Hold 2s**: Runs `upm_hook_hold_2s.sh` to open the `pishutdown` dialog.
3.  **Hold 5s**: Runs `upm_hook_hold_5s.sh` and flashes the screen black and
    back on 3 times via `fb0/blank` and `bl_power`. This warns that a force
    shutdown is imminent; release now to cancel.
4.  **Hold 10-30s** (`UPM_LONG_PRESS_SEC`, default `10s`): Runs
    `upm_hook_hold_10s.sh`, executing `shutdown --halt --poweroff now`.

**Safety Protections**:
- **Backlight Restore Trap**: `upm_backlight_flash()` traps `SIGTERM`/`SIGINT`
  and restores original `fb0/blank` and `bl_power` values so early release
  never leaves a black screen.
- **Safe Timer Kill (CWE-829)**: `upm_kill_timer_safely()` verifies
  `ppid == $$` before calling `kill` and `wait` on `$TIMER_PID`, preventing
  accidental termination of reused PIDs and avoiding zombie processes.
- **Bounded Hook Execution**: `_run_hook()` checks `-f` and `-x` on the hook
  path and runs `timeout 30 bash "$hook_path" &` so a stuck hook cannot hang
  the daemon.

---

## Part 2: Battery and Power Saving Monitor

The goal is to save battery when the power is low or the screen is off. It also
prevents the system from slowing down unexpectedly.

This service uses zero CPU polling. It combines `udevadm --kernel`
(`power_supply`, `drm`, and optional `upm_mon`) with dual `inotifywait`
watchers (`bl_power` and `/run/upm/{ext_display_sleep,mode_reload}`) piped
through a FIFO in `/run/upm/`.

### 1. 3-Layer Priority Policy & Profile Application

The system listens for up to five event sources:
*   **a. Internal screen backlight power (`bl_power`)**: Monitored via
    `inotifywait -m -e modify "$bl_path/bl_power"`.
*   **b. Charger & external display (HDMI)**: Monitored via `udevadm`
    (`power_supply` and `drm` subsystems).
*   **c. Battery level changes**: Monitored via `udevadm` (`power_supply`).
*   **d. Runtime IPC & USM display sleep**: Monitored via `inotifywait` on
    `/run/upm` filtered to `ext_display_sleep` and `mode_reload`.
*   **e. Optional kernel voltage-sag events (`upm_mon`)**: Monitored via
    `udevadm monitor --kernel --subsystem-match=upm_mon` (`KOBJ_CHANGE`,
    appended when `UPM_ENABLE_KERNEL_MON != "false"`; never `inotifywait`,
    as Linux sysfs does not support inotify).

#### 1.1 3-Layer Priority & Hysteresis Rules
Higher layers temporarily override lower layers without erasing persisted
lower-layer state:
*   **Layer 3 — Ultra Powersave (`ultra`, read-only, 0s immediate)**:
    Entered when discharging `< 10%` (`UPM_ULTRA_ENTER_DISCHARGE_PCT`) or
    charging `< 4%` (`UPM_ULTRA_ENTER_CHARGE_PCT`); while active, charging
    must reach `>= 6%` (`UPM_ULTRA_EXIT_CHARGE_PCT`) to exit.
*   **Layer 2 — Manual Locked Mode (`powersave` / `custom`)**:
    Persisted in `/var/lib/upm/active_mode`; overrides Layer 1 (including
    screen-off and 10%–30% low battery, firing a deduplicated low-battery
    notice).
*   **Layer 1 — Built-in Auto (`ac` / `normal` / `powersave`)**:
    When `active_mode=auto`: screen-off (`bl_power=4`) without active external
    display -> `powersave`; charging/full -> `ac`; discharging `<= 30%`
    (`UPM_BATT_CAP_LOW`) -> `powersave`; otherwise -> `normal`.

#### 1.2 Profile Application Actions (`_upm_apply_profile`)
Editable modes (`ac`, `normal`, `powersave`, `custom`) are loaded from
`/etc/upm/profiles.conf` (pure key=value whitelist, never `source`d); `ultra`
reads `UPM_ULTRA_*` from `/etc/upm/upm.conf`:
*   **CPU Cores (`cpuset`)**: Sets `user.slice` `AllowedCPUs` (`0`, `0-1`, or
    `0-3`) via `systemctl set-property --runtime` (never touches
    `cpu*/online`; falls back with WARN on failure; restores `0-3` on exit).
*   **CPU Frequency & Hooks**: Sets `scaling_governor=ondemand`, clamps
    `scaling_max_freq` to `cpuinfo_max_freq`, and runs
    `upm_hook_freq_powersave.sh` (`powersave`/`ultra`) or
    `upm_hook_freq_restore.sh` (`ac`/`normal`/`custom`).
*   **Brightness & Runtime IPC**: Applies brightness only when live
    `bl_power != 4` (avoids waking `ocp8178_bl`), and atomically writes
    `EFFECTIVE_MODE` and `ULTRA_ACTIVE` to `/run/upm/runtime_state`.

### Logic Flow Chart

```text
 [ udevadm --kernel ]        [ dual inotifywait ]
(power_supply / drm /      (bl_power & /run/upm:
 optional upm_mon)        ext_display_sleep,mode_reload)
        \                         /
         +---> [ Named Pipe ] <--+
                      |
                      v
               [ Read Events ]
                      |
       +--------------+------------------+
       | (upm_mon fast path,             | (battery / drm / bl / run)
       |  no debounce)                   v
       v                     [ 3-Layer Decision Matrix ]
 [ Read status ]             L3: ultra (4%/6%/10% hyst)
       |                     L2: locked (powersave|custom)
       v                     L1: auto (ac|normal|powersave)
 [ Notify +                              |
   voltage_sag hook ]      +-------------+-------------+
                           | (ultra / 4->0 wake /      | (other state
                           |  mode_reload / boot)      |  change)
                           v                           v
                    [ 0s Immediate ]          [ Debounce Timer ]
                     (kill timer)              (default 5s, 1-60s)
                           |                           |
                           +-------------+-------------+
                                         v
                               [ _upm_apply_profile ]
                               1. cpuset user.slice AllowedCPUs
                               2. ondemand + scaling_max_freq + hook
                               3. brightness (if bl_power != 4)
                               4. atomic /run/upm/runtime_state
```

### 1.5 Decoupling and Testability
To test the rules easily without real hardware, the logic lives in a pure,
side-effect-free function `upm_decide_target_state` taking 6 inputs
(`bl_power`, `has_ext`, `batt_cap`, `is_charging`, `ultra_active`,
`locked_mode`). It reads no sysfs or state files and never reads
`/sys/class/upm_mon/`. When `upm_mon.ko` applies a transient `FREQ_QOS_MAX`
ceiling, Linux enforces the lower of `FREQ_QOS_MAX` and userspace
`scaling_max_freq`. Run `upm test_logic` or `bash tests/run_tests.sh` to
verify all 58 offline mock cases.

### 1.6 System to User Notifications
Background services run as `root` and cannot directly talk to the desktop.
`upm_notify_user()` resolves the active non-root user via `loginctl` (with
`who` fallback), rejects UID `0`, verifies `/run/user/$uid/bus`, and injects
`DBUS_SESSION_BUS_ADDRESS` via `sudo -u`. Desktop hooks (`hold_2s`,
`short_press`) additionally inject `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR`.

### 1.7 fakebin/grep Workaround

#### Purpose

The `pishutdown` tool scans for HID keyboard devices at startup using
`grep -q "Human Interface Device.*Keyboard"`. On the uConsole hardware, this
detection logic can cause `pishutdown` to refuse to start.

#### Implementation

During installation, a fake `grep` script is placed in the user's
`~/.local/fakebin/` directory. When it detects the specific pattern
(`-q Human Interface Device.*Keyboard`), it returns exit 0 immediately.
All other invocations are delegated to the system `/bin/grep`.

`upm_hook_hold_2s.sh` uses `PATH="$USER_HOME/.local/fakebin:$PATH"` to
prioritize this fake grep over the system grep, but only within the
`pishutdown` execution environment.

#### Known Limitations

- This is a PATH injection workaround that may affect other `grep` calls
  in the same shell environment
- If `pishutdown` updates its detection pattern, this workaround will
  silently break
- Long-term, consider fixing upstream in `pishutdown` or replacing with
  a wrapper script

### 1.8 State Persistence, Battery Hooks, Debounce, and Sysfs

- **Persistent Mode & Profiles**: `/var/lib/upm/active_mode` stores Layer 2
  (`auto`, `powersave`, or `custom`), and `/etc/upm/profiles.conf` stores
  editable per-mode cores, frequency, and brightness (`0644`, atomic writes).
  Legacy `*_manual_override` and `low_battery_breakthrough` flags are retired.
- **Unified Brightness & Hotkey Sync**: All brightness transitions flow
  through `_upm_apply_profile()`. Manual/hotkey `upm bright` syncs the new
  level into the active profile in `profiles.conf`, and is rejected (`rc=1`)
  while Layer 3 `ultra` is active.
- **Single-Writer IPC**: CLI/menu writes signal a live battery daemon via
  atomic `/run/upm/mode_reload` (never `touch`); the daemon owns hardware
  application and publishes `/run/upm/runtime_state`.
- **Battery & Voltage-Sag Hooks**: Crossing `50%`, `20%`, `10%`, or `5%`
  triggers `upm_hook_batt_{below,above}_{50,20,10,5}.sh`; `upm_mon.ko` alerts
  trigger `upm_hook_voltage_sag.sh` via `_run_hook()`.
- **Interruptible Debounce**: The debounce subshell traps `SIGTERM`/`SIGINT`
  to kill `$sleep_pid` immediately and checks `kill -0 "$monitor_pid"` before
  applying changes; `ultra`, `4->0` wake, `mode_reload`, and boot apply at 0s.
- **Event Listeners**:
  - `stdbuf -oL udevadm monitor --kernel --subsystem-match=power_supply`
    `--subsystem-match=drm` (plus `--subsystem-match=upm_mon` if enabled)
  - `inotifywait -m -e modify "$bl_path/bl_power"`
  - `stdbuf -oL inotifywait -m -e close_write,moved_to,delete`
    `--include '/(ext_display_sleep|mode_reload)$' --format '%f' /run/upm`
- **Hardware Sysfs Paths**:
  - `/sys/devices/system/cpu/cpufreq/policy0`
  - `/sys/class/power_supply`
  - `/sys/class/backlight`
  - `/sys/class/graphics/fb0`
  - `/sys/class/drm/card*-HDMI-*/status`
  - `/sys/class/upm_mon/upm_mon0/` (Optional)

---

## Part 3: FHS Deployment, Systemd Protection, and Uninstallation

### 3.1 FHS Deployment Paths & Upgrade Preservation
- `/usr/local/bin/upm`: Thin CLI entrypoint (`src/upm-cli.sh`) sourcing
  `/opt/upm/lib/*.sh`.
- `/opt/upm/lib/*.sh`: Modular pure Bash libraries (`common`, `profiles`,
  `hardware`, `policy`, `kernel_mon`, `commands`, `monitor_power_key`,
  `monitor_battery`; `root:root 0644`).
- `/usr/local/bin/upm-uninstall`: Generated 1:1 uninstaller script.
- `/usr/local/libexec/upm-ui-helper`: Optional Polkit-restricted whitelist
  helper (`root:root 0755`, `env -i` under root).
- `/opt/upm/upm-tray` & `/opt/upm/i18n/{en,zh_TW}.sh`: Optional locally built
  GTK3/AppIndicator SNI tray binary (`0755`) and i18n bundles (`0644`, parsed
  via pure `key=value`).
- `/opt/upm/upm.version`: Installed semantic version (`VERSION`).
- `/opt/upm/upm-mon.version`: Installed optional `upm_mon.ko` version.
- `/opt/upm/hooks/upm_hook_*.sh`: Lifecycle hooks (`short_press`, `hold_2s`,
  `hold_5s`, `hold_10s`, `freq_powersave`, `freq_restore`, `voltage_sag`,
  `batt_{above,below}_{50,20,10,5}`). Upgrades display a `diff` preview and
  prompt before overwriting user-modified hooks.
- `/etc/upm/upm.conf` & `/etc/upm/profiles.conf`: User configuration and
  per-mode profiles (`root:root 0644`). Upgrades preserve existing files
  (saving new `upm.conf` defaults to `/etc/upm/upm.conf.new`).
- `/run/upm/`: Runtime locks (`upm_power_key.lock`, `upm_battery.lock`),
  event FIFOs (`*.fifo`), `runtime_state`, `mode_reload`, `ext_display_sleep`.
- `/var/lib/upm/`: Persistent state (`active_mode`, `kernel_mon.state`).
- `/var/log/upm.log`: Runtime log file.
- `/etc/systemd/system/upm_{power_key,batt}_monitor.service`: Systemd units.
- `/etc/polkit-1/rules.d/99-upm-pishutdown.rules` &
  `/usr/share/polkit-1/actions/org.uconsole.upm.policy`: Polkit rules for
  passwordless power-off/reboot and local-active `org.uconsole.upm.ui-helper`.
- `~/.config/systemd/user/upm-tray.service`: Optional user service for
  `upm-tray` (`WantedBy=graphical-session.target`, `WAYLAND_DISPLAY`).
- `~/.config/autostart/upm-tray.desktop`: XDG autostart launcher that imports
  `WAYLAND_DISPLAY` and starts `upm-tray.service` once desktop is ready.
- `~/.local/fakebin/grep`: `pishutdown` HID workaround (`src/fakebin/grep`).
- `/lib/modules/<kver>/extra/upm_mon.ko`: Optional locally built kernel module
  (loaded by `upm_batt_monitor.service`, never via `/etc/modules-load.d/`).

### 3.2 Systemd Crash-Loop Protection & Ordering
Both `upm_power_key_monitor.service` and `upm_batt_monitor.service` define:
- `StartLimitIntervalSec=300` and `StartLimitBurst=5`
- `Restart=always` and `RestartSec=5`
`upm_batt_monitor.service` also sets `After=network.target ssh.service` so
controlled `upm_mon.ko` loading occurs only after network and SSH are ready.

### 3.3 Clean Uninstallation (`upm-uninstall`)
`generate_uninstaller()` in `install.sh` stops and disables services, unloads
and removes `/lib/modules/*/extra/upm_mon.ko*` (`depmod -a`), removes all
binaries, `/opt/upm/{lib,i18n,upm-tray}`, `upm-ui-helper`,
`org.uconsole.upm.policy`, `upm-tray.service`, `upm-tray.desktop`, version
files, state (`/var/lib/upm`), logs, systemd units, and Polkit rules. User
(`/etc/upm/{upm,profiles}.conf`) and hooks (`/opt/upm/hooks/`) are preserved.

### 3.4 System Tray (`ui/upm_tray/`) Menu-to-Command Mapping & 6-State Icons
`upm-tray` runs via `systemd --user` (`upm-tray.service`), watches `/run/upm`,
`/var/lib/upm`, and `/etc/upm` via `GFileMonitor` (parent-dir fallback, zero
polling), and invokes `/usr/bin/pkexec /usr/local/libexec/upm-ui-helper` via
`g_spawn_async()` (`argv[]` directly, no `/bin/sh`):

| Menu Level & Item | Helper Invocation Arguments |
| :--- | :--- |
| L1: Status / `Ultra [Read-Only]` | None (refreshed via `GFileMonitor`) |
| L1: `Auto` / `Powersave` / `Custom` | `mode <auto\|powersave\|custom>` |
| L2: Cores (`1`/`2`/`4`) | `set-profile <p> cores <1\|2\|4>` |
| L2: Freq (`1.5`–`2.4 GHz`) | `set-profile <p> freq <kHz>` |
| L2: Bright (`2`/`3`/`5`/`7`/`9`) | `set-profile <p> bright <2\|3\|5\|7\|9>` |
| L2: `Reset Defaults` | `reset-profile <p>` |

| UPM State | Tray Icon Name | Meaning |
| :--- | :--- | :--- |
| `ac` | `ac-adapter` | External AC power active |
| `normal` | `battery-good` | Normal battery discharge |
| `powersave` | `battery-low` | Powersave mode active |
| `custom` | `power-profile-performance-symbolic` | Custom user profile locked |
| `ultra` | `battery-caution` | Ultra low-battery lock |
| `stopped` | `battery-missing` | Battery monitor stopped |

---

## Part 4: Optional Kernel Accelerator (`upm_mon.ko`)

### 4.1 Transient Voltage-Sag Root Cause & SoC Limit
Under heavy 4G/CPU load spikes on CM5, 18650 battery internal resistance can
cause millisecond-level voltage sag that trips DA9091 CPU halt before userspace
Bash polling could react. `upm_mon.ko` reacts inside a kernel Threaded IRQ to
apply a temporary CPU frequency cap. Note that `upm_mon.ko` does not improve
battery percentage accuracy: Linux `axp20x_battery` reads AXP228 `0xB9` at 1%
integer resolution, bounded by cell impedance and calibration.

### 4.2 Kernel vs Userspace Boundary & Stack Isolation
- **Kernel (`kernel/upm_mon/`)**: Sub-millisecond AXP228 `LOW_PWR_LVL1` IRQ
  handling, temporary `FREQ_QOS_MAX` throttling with one-shot `delayed_work`
  recovery, and `kobject_uevent_env(KOBJ_CHANGE)` event emission.
- **Userspace (`src/upm-cli.sh`)**: Policy state machine, debounce, hooks,
  desktop notifications, power-key `0x36` management, and controlled loading.
- **Stack Isolation**: `src/`, `tests/`, and default `install.sh` remain 100%
  Pure Native Bash with zero compiler dependencies; removing `kernel/upm_mon/`
  leaves core UPM fully functional.

### 4.3 Sysfs ABI (`/sys/class/upm_mon/upm_mon0/`) & Register Safety
- `api_version` (`0444`): Major.minor version (`1.0`); UPM verifies major `1`.
- `enable` (`0644`): Safe-Start defaults to `0`; UPM writes `1` after checks.
- `throttle_freq_khz` (`0644`): Transient CPU frequency ceiling (kHz).
- `hold_ms` (`0644`): Auto-recovery hold window (ms).
- `low_pwr_level_pct` (`0644`): AXP228 `0xE6` Bits `[7:4]` (`5-20%`), restored
  on module unload. Registers `0x31` (VOFF) and `0x36` (PEK) are never touched.
- `status` (`0444`): Single-line `state=... alerts=... last_ts_ms=...`
  `last_reason=... seq=...` summary for fast Bash parsing.
- `inject_test` (`0200`): Software self-test trigger (no PMIC writes).

### 4.4 Three-Layer Anti-Hang Defense
1. **Code Layer**: Public `<linux/mfd/axp20x.h>` access, CM5 DT model check,
   Safe-Start `enable=0`, PM suspend/resume notifier, strict reverse teardown
   in `module_exit()`, and strict prohibition of `rmmod -f`.
2. **Controlled Loading & Circuit Breaker**: Never uses `/etc/modules-load.d/`.
   `upm_batt_monitor.service` (`After=network.target ssh.service`) enforces a
   3-state `/var/lib/upm/kernel_mon.state` (`clean_ok` / `loading` / `running`)
   around `modprobe -b upm_mon`; any unclean exit latches refusal until manual
   `sudo upm reset_kernel_mon`. Appending `modprobe.blacklist=upm_mon` to
   `/boot/firmware/cmdline.txt` is documented strictly as an emergency-only
   offline recovery escape hatch and must never be edited in routine tests.
3. **Optional Host Diagnostics**: For kernel development, users may optionally
   enable `RuntimeWatchdogSec=14s`, `panic=10`, or `dtoverlay=ramoops`.

### 4.5 Testing Strategy
- **Offline CI Suite**: `bash tests/run_tests.sh` verifies syntax, ShellCheck,
  80-char limits, no `+x` repo permissions (including `kernel/`, `ui/`), mock
  cases (`tests/cases/test_kernel_mon.sh` TC1–TC6).
- **CM5 On-Device Manual Tests**: `tests/manual/test_upm_mon_{load_unload,`
  `verify,functional}.sh` (`MT1`–`MT3`, stored `0644`, never auto-executed by
  `run_tests.sh`) verify real load/unload cycles, I2C registers, throttling,
  auto-recovery, and `udevadm` events.

---

# 中文版說明 (Traditional Chinese)

## 1. 雙服務架構 (Dual-Service Architecture)

本專案解決了 ClockworkPi uConsole（特別是 CM5）長按電源鍵會當機的問題。為
了讓系統非常穩定，我們將程式分成兩個獨立的背景服務：

1.  **電源鍵監控 (`upm_power_key_monitor.service`)**：處理實體按鍵、螢幕警
    告與安全關機。
2.  **電池監控 (`upm_batt_monitor.service`)**：處理電池省電、外接螢幕檢查
    與 CPU 頻率調整。

兩個服務都很輕量，並且不使用 CPU 輪詢 (Zero Polling)。
CM5 可選配核心加速器（`upm_mon.ko`，見第四部分）處理毫秒級壓降，透過三態閉環
受控載入；未安裝或停用時自動降級為 100% 純 userspace 運作。

---

## 第一部分：電源鍵監控服務

### 1.1 設計概念、CM5 接管與 0% CPU 耗損
舊的工具常以 `sleep` 迴圈輪詢硬體，會浪費 CPU 電力。本服務使用
`evtest --grab`（`EVIOCGRAB`）讀取 `axp221-pek`，並透過 `/run/upm/` 的
FIFO 傳遞事件；待機時完全休眠，耗用 0% CPU。

因 `evtest --grab` 持有 `EVIOCGRAB` 獨佔鎖定，安裝程式與互動測試在存取
裝置前，皆須以 `timeout 0.1 evtest --grab` 預檢並停止
`upm_power_key_monitor.service`。

**CM5 硬體限定與 AXP228 軟體接管**：
`install.sh` 與 `upm_monitor_power_key()` 均會檢查
`/proc/device-tree/model` 是否含 `"Compute Module 5"`。因 CM5 上 AXP228
預設的 10 秒硬體斷電無法完整切電並會導致當機，服務會以 `i2cget`/`i2cset`
（bus `3`, addr `0x34`, reg `0x36`）備份 `ORIG_I2C_VAL` 並寫入 `0x53`，
關閉硬體 10 秒斷電以由軟體接管。

**關鍵風險與還原 Trap**：
關閉硬體斷電期間系統沒有硬體斷電後備；若發生 kernel panic 或 daemon 崩潰，
須拔除電池才能強制斷電。因此 `upm_power_key_cleanup()` 必須在 `EXIT` trap
（啟用 `set +e`）中還原 `ORIG_I2C_VAL`，確保清理流程不中斷。
選配模組 `upm_mon.ko` 不會接管 `axp221-pek`（`EVIOCGRAB`），也絕不觸碰暫存器
`0x36`，該暫存器始終由本服務單一管理。

### 1.2 邏輯流程圖

```text
[ 硬體電源鍵 ]
      |
 ( 休眠等待，0% CPU )
      |
  +---+---+
  |       |
[ 按下 ] [ 放開 ]
  |       |
開始 2s/5s/ +----------------------+
10-30s 計時 | (停止計時)            |
  |         v                      v
  v     < 0.05s               0.05s - 0.7s
[ 執行 ]    |                      |
            v                      v
       無效操作 (忽略)        檢查 >1s 冷卻時間
                                   |
                                   v
                             [ 執行短按 Hook ]
```

### 1.3 時間軸、警告與安全防護機制
為了避免誤觸導致資料遺失，電源鍵採用分段時間軸：
1.  **短按（0.05–0.7 秒）**：通過 `> 1s` 冷卻後執行
    `upm_hook_short_press.sh`（含選用 USM
    `~/.local/bin/usm-cli.sh screen-switch` 整合）。
2.  **長按 2 秒**：執行 `upm_hook_hold_2s.sh` 呼叫 `pishutdown` 視窗。
3.  **長按 5 秒**：執行 `upm_hook_hold_5s.sh`，並透過 `fb0/blank` 與
    `bl_power` 讓螢幕黑亮閃爍 3 次，警告即將強制關機，誤按請立即放開。
4.  **長按 10–30 秒**（`UPM_LONG_PRESS_SEC`，預設 `10s`）：執行
    `upm_hook_hold_10s.sh`，呼叫 `shutdown --halt --poweroff now`。

**安全防護機制**：
- **背光還原 Trap**：`upm_backlight_flash()` 攔截 `SIGTERM`/`SIGINT`，
  還原原本的 `fb0/blank` 與 `bl_power` 數值，提早放開不會卡在黑屏。
- **安全停止計時器（CWE-829）**：`upm_kill_timer_safely()` 在 `kill` 與
  `wait` `$TIMER_PID` 前檢查 `ppid == $$`，避免誤殺重用 PID 並防殭屍行程。
- **Hook 執行逾時保護**：`_run_hook()` 檢查檔案存在（`-f`）與可執行
  （`-x`），並以 `timeout 30 bash "$hook_path" &` 執行，避免卡死服務。

---

## 第二部分：電池與省電監控服務

這個服務的目標是在電量低或螢幕關閉時節省電力，並且防止系統在運作時突然變慢。
它同樣不使用 CPU 輪詢，而是結合 `udevadm --kernel`（`power_supply`、`drm` 與
選配 `upm_mon`）與雙 `inotifywait`（`bl_power` 與
`/run/upm/{ext_display_sleep,mode_reload}`），透過 `/run/upm/` 的 FIFO 接收
事件。

### 1. 三層優先權策略與設定檔套用

系統最多監控五個事件來源：
*   **a. 內建螢幕背光電源（`bl_power`）**：透過
    `inotifywait -m -e modify "$bl_path/bl_power"` 監聽。
*   **b. 充電線插拔與外接螢幕（HDMI）**：透過 `udevadm` 監聽
    `power_supply` 與 `drm` 子系統。
*   **c. 電池電量改變**：透過 `udevadm` 監聽 `power_supply`。
*   **d. 執行期 IPC 與 USM 外接休眠**：透過 `inotifywait` 監聽 `/run/upm`，
    僅濾出 `ext_display_sleep` 與 `mode_reload`。
*   **e. 選配核心壓降告警（`upm_mon`）**：當
    `UPM_ENABLE_KERNEL_MON != "false"` 時，透過
    `udevadm monitor --kernel --subsystem-match=upm_mon` 接收 `KOBJ_CHANGE`
    （絕不用 `inotifywait`，因 Linux sysfs 不支援 inotify）。

#### 1.1 三層優先權與遲滯規則
高層僅暫時覆蓋低層，絕不清除低層持久化紀錄：
*   **第三層 — 超級省電（`ultra`，唯讀，0 秒立即套用）**：
    放電 `< 10%`（`UPM_ULTRA_ENTER_DISCHARGE_PCT`）或充電 `< 4%`
    （`UPM_ULTRA_ENTER_CHARGE_PCT`）強制進入；啟動後充電須達 `>= 6%`
    （`UPM_ULTRA_EXIT_CHARGE_PCT`）才解除。
*   **第二層 — 手動鎖定模式（`powersave` / `custom`）**：
    持久化於 `/var/lib/upm/active_mode`，優先於第一層（息屏與 `10%–30%`
    低電量皆維持鎖定，並發送去重低電提醒）。
*   **第一層 — 內建自動模式（`ac` / `normal` / `powersave`）**：
    當 `active_mode=auto`：內建關屏（`bl_power=4`）且無作用中外接螢幕進
    `powersave`；充電／滿電進 `ac`；放電 `<= 30%`（`UPM_BATT_CAP_LOW`）進
    `powersave`；其餘進 `normal`。

#### 1.2 設定檔套用動作（`_upm_apply_profile`）
可編輯模式（`ac`、`normal`、`powersave`、`custom`）自 `/etc/upm/profiles.conf`
以純 key=value 白名單載入（絕不 `source`）；`ultra` 讀取 `upm.conf` 的
`UPM_ULTRA_*`：
*   **CPU 核數（`cpuset`）**：透過 `systemctl set-property --runtime` 設定
    `user.slice` `AllowedCPUs`（`0`、`0-1`、`0-3`），嚴禁寫入 `cpu*/online`；
    失敗僅印 WARN 降級，結束時還原 `0-3`。
*   **CPU 頻率與 Hooks**：設 `scaling_governor=ondemand`、夾緊
    `scaling_max_freq` 至 `cpuinfo_max_freq`，並執行
    `upm_hook_freq_powersave.sh`（`powersave`/`ultra`）或
    `upm_hook_freq_restore.sh`（`ac`/`normal`/`custom`）。
*   **背光與執行期 IPC**：僅於即時 `bl_power != 4` 時寫入背光（避免喚醒
    `ocp8178_bl`），並原子寫入 `EFFECTIVE_MODE` 與 `ULTRA_ACTIVE` 至
    `/run/upm/runtime_state`。

### 邏輯流程圖

```text
 [ udevadm --kernel ]         [ 雙 inotifywait ]
(電量/充電/HDMI/          (bl_power 與 /run/upm:
 選配 upm_mon)           ext_display_sleep,mode_reload)
        \                         /
         +---> [ Named Pipe ] <--+
                      |
                      v
               [ 讀取事件 ]
                      |
       +--------------+------------------+
       | (upm_mon 快速通道，             | (電量 / HDMI / bl / run)
       |  無防抖)                        v
       v                      [ 三層決策狀態機 ]
 [ 讀取 status ]              L3: ultra (4%/6%/10% 遲滯)
       |                      L2: 手動鎖定 (powersave|custom)
       v                      L1: 自動 (ac|normal|powersave)
 [ 通知 +                                |
   voltage_sag hook ]      +-------------+-------------+
                           | (ultra / 4->0 喚醒 /      | (其他狀態變更)
                           |  mode_reload / 開機)      v
                           v                  [ 防抖計時器 ]
                    [ 0 秒立即套用 ]          (預設 5s，1-60s)
                     (取消舊計時)                      |
                           |                           |
                           +-------------+-------------+
                                         v
                               [ _upm_apply_profile ]
                               1. cpuset user.slice AllowedCPUs
                               2. ondemand + scaling_max_freq + hook
                               3. 背光亮度 (僅 bl_power != 4)
                               4. 原子寫入 /run/upm/runtime_state
```

### 1.5 程式解耦與測試
為了解決硬體測試的困難，判斷邏輯獨立於無副作用的純函式
`upm_decide_target_state`，接收 6 個參數（`bl_power`、`has_ext`、`batt_cap`、
`is_charging`、`ultra_active`、`locked_mode`），不讀取任何 sysfs 或狀態檔，
也絕不讀取 `/sys/class/upm_mon/`。當 `upm_mon.ko` 施加暫態 `FREQ_QOS_MAX`
上限時，核心自動與 userspace `scaling_max_freq` 取較低值。可透過
`upm test_logic` 或 `bash tests/run_tests.sh` 離線驗證全部 58 條 mock 案例。

### 1.6 系統與使用者的桌面通知
背景服務以 `root` 執行，無法直接存取使用者桌面。`upm_notify_user()` 先透過
`loginctl`（備援 `who`）找出作用中的非 root 使用者、拒絕 UID `0`、檢查
`/run/user/$uid/bus` 存在後，才以 `sudo -u` 注入 `DBUS_SESSION_BUS_ADDRESS`；
桌面 hooks（`hold_2s`、`short_press`）另注入 `WAYLAND_DISPLAY` 與
`XDG_RUNTIME_DIR`。

### 1.7 fakebin/grep 繞過機制

#### 目的

`pishutdown` 工具在啟動時會透過
`grep -q "Human Interface Device.*Keyboard"` 掃描系統中的 HID 鍵盤裝置。
在 uConsole 的硬體環境中，此偵測邏輯可能導致 `pishutdown` 誤判而拒絕啟動。

#### 實作方式

安裝時會在使用者的 `~/.local/fakebin/` 目錄放置一個偽裝的 `grep` 腳本，
當偵測到特定 pattern (`-q Human Interface Device.*Keyboard`) 時直接回傳
exit 0，其餘情況則委託給系統 `/bin/grep`。

`upm_hook_hold_2s.sh` 透過 `PATH="$USER_HOME/.local/fakebin:$PATH"` 將此
偽裝 grep 優先於系統 grep，僅在 `pishutdown` 的執行環境中生效。

#### 已知限制

- 此為 PATH 注入 workaround，可能影響同一環境中其他 grep 呼叫
- 若 `pishutdown` 更新偵測 pattern，此 workaround 會無聲失效
- 長期應考慮在 `pishutdown` 上游修復或改用 wrapper 腳本替代

### 1.8 狀態持久化、電量 Hooks、可中斷防抖與 Sysfs 節點

- **持久化模式與設定檔**：`/var/lib/upm/active_mode` 儲存第二層模式
  （`auto`、`powersave`、`custom`），`/etc/upm/profiles.conf` 儲存可編輯模式之
  核數、頻率與亮度（`0644` 原子寫入）。舊 `*_manual_override` 與
  `low_battery_breakthrough` 已退場。
- **統一亮度來源與熱鍵回寫**：所有亮度切換統一經 `_upm_apply_profile()` 套用；
  手動／熱鍵 `upm bright` 同步回寫當下模式至 `profiles.conf`，處於 `ultra` 時
  鎖定拒寫（回傳 `1`）。
- **單一寫入者 IPC**：CLI 與選單變更透過原子寫入 `/run/upm/mode_reload`
  （禁用 `touch`）通知存活之背景服務統一套用並更新 `/run/upm/runtime_state`。
- **電量與壓降 Hooks**：跨越 `50%`、`20%`、`10%`、`5%` 時觸發
  `upm_hook_batt_{below,above}_{50,20,10,5}.sh`；收到 `upm_mon.ko` 告警時透過
  `_run_hook()` 觸發 `upm_hook_voltage_sag.sh`。
- **可中斷防抖與 0 秒即時路徑**：防抖子行程攔截 `SIGTERM`/`SIGINT` 立即終止
  `$sleep_pid` 並驗證 `kill -0 "$monitor_pid"`；`ultra`、`4->0` 喚醒、
  `mode_reload` 與開機初始化均採 0 秒同步套用。
- **事件監聽命令**：
  - `stdbuf -oL udevadm monitor --kernel --subsystem-match=power_supply`
    `--subsystem-match=drm`（啟用核心監控時加上 `--subsystem-match=upm_mon`）
  - `inotifywait -m -e modify "$bl_path/bl_power"`
  - `stdbuf -oL inotifywait -m -e close_write,moved_to,delete`
    `--include '/(ext_display_sleep|mode_reload)$' --format '%f' /run/upm`
- **硬體 Sysfs 路徑**：
  - `/sys/devices/system/cpu/cpufreq/policy0`
  - `/sys/class/power_supply`
  - `/sys/class/backlight`
  - `/sys/class/graphics/fb0`
  - `/sys/class/drm/card*-HDMI-*/status`
  - `/sys/class/upm_mon/upm_mon0/`（選配）

---

## 第三部分：FHS 部署路徑、Systemd 保護與清理移除

### 3.1 FHS 部署路徑與升級保留原則
- `/usr/local/bin/upm`：薄入口 CLI 腳本（`src/upm-cli.sh`），載入
  `/opt/upm/lib/*.sh`。
- `/opt/upm/lib/*.sh`：模組化純 Bash 函式庫（`common`、`profiles`、
  `hardware`、`policy`、`kernel_mon`、`commands`、`monitor_power_key`、
  `monitor_battery`；`root:root 0644`）。
- `/usr/local/bin/upm-uninstall`：安裝程式生成的 1:1 移除腳本。
- `/usr/local/libexec/upm-ui-helper`：選配 Polkit 受限白名單 helper
  （`root:root 0755`，root 下採 `env -i` 清環境）。
- `/opt/upm/upm-tray` 與 `/opt/upm/i18n/{en,zh_TW}.sh`：選配本機編譯
  GTK3/AppIndicator SNI 系統匣（`0755`）與語系檔（`0644`，純 `key=value`
  解析）。
- `/opt/upm/upm.version`：已安裝的語意化版本檔（`VERSION`）。
- `/opt/upm/upm-mon.version`：已安裝的選配 `upm_mon.ko` 版本檔。
- `/opt/upm/hooks/upm_hook_*.sh`：生命週期 hooks（`short_press`、
  `hold_2s`、`hold_5s`、`hold_10s`、`freq_powersave`、`freq_restore`、
  `voltage_sag`、`batt_{above,below}_{50,20,10,5}`）。升級時若偵測到使用者
  修改，會先顯示 `diff` 並詢問確認後才覆寫。
- `/etc/upm/upm.conf` 與 `/etc/upm/profiles.conf`：使用者設定檔與模式設定
  （`root:root 0644`）。升級時保留既有檔案（新版 `upm.conf` 另存
  `/etc/upm/upm.conf.new`）。
- `/run/upm/`：執行期鎖定檔（`upm_power_key.lock`、`upm_battery.lock`）、
  事件 FIFO（`*.fifo`）、`runtime_state`、`mode_reload`、`ext_display_sleep`。
- `/var/lib/upm/`：持久化狀態檔（`active_mode`、`kernel_mon.state`）。
- `/var/log/upm.log`：執行期日誌檔。
- `/etc/systemd/system/upm_{power_key,batt}_monitor.service`：Systemd
  服務設定檔。
- `/etc/polkit-1/rules.d/99-upm-pishutdown.rules` 與
  `/usr/share/polkit-1/actions/org.uconsole.upm.policy`：允許桌面使用者免密碼
  執行關機／重開機與本機作用中工作階段之 `org.uconsole.upm.ui-helper`。
- `~/.config/systemd/user/upm-tray.service`：選配使用者層級 `upm-tray` 服務
  （`WantedBy=graphical-session.target`、`WAYLAND_DISPLAY`）。
- `~/.config/autostart/upm-tray.desktop`：XDG 自啟動項目，於桌面就緒後匯入
  `WAYLAND_DISPLAY` 並啟動 `upm-tray.service`。
- `~/.local/fakebin/grep`：`pishutdown` HID 偵測繞過腳本
  （`src/fakebin/grep`）。
- `/lib/modules/<kver>/extra/upm_mon.ko`：選配本機編譯核心模組（由
  `upm_batt_monitor.service` 受控載入，嚴禁使用 `/etc/modules-load.d/`）。

### 3.2 Systemd 崩潰迴圈保護與啟動順序
`upm_power_key_monitor.service` 與 `upm_batt_monitor.service` 皆設定：
- `StartLimitIntervalSec=300` 與 `StartLimitBurst=5`
- `Restart=always` 與 `RestartSec=5`
`upm_batt_monitor.service` 另設定 `After=network.target ssh.service`，確保網路
與 SSH 就緒後才受控載入 `upm_mon.ko`。

### 3.3 乾淨移除（`upm-uninstall`）
`install.sh` 中的 `generate_uninstaller()` 會停止並停用服務、卸載並移除
`/lib/modules/*/extra/upm_mon.ko*`（`depmod -a`），並 1:1 清除程式本體、
`/opt/upm/{lib,i18n,upm-tray}`、`upm-ui-helper`、`org.uconsole.upm.policy`、
`upm-tray.service`、`upm-tray.desktop`、版本檔、執行期狀態（`/var/lib/upm`）
、日誌、systemd 單位與 Polkit 規則；使用者設定檔（`/etc/upm/{upm,profiles}.conf`）
與 hooks（`/opt/upm/hooks/`）預設予以保留。

### 3.4 系統匣（`ui/upm_tray/`）2 層選單呼叫對應與 6 態圖示
`upm-tray` 以 `systemd --user`（`upm-tray.service`）執行，透過 `GFileMonitor`
監聽 `/run/upm`、`/var/lib/upm`、`/etc/upm`（含父目錄備援、零輪詢），並由
`g_spawn_async()` 直傳 `argv[]` 呼叫
`/usr/bin/pkexec /usr/local/libexec/upm-ui-helper`（絕不經 `/bin/sh`）：

| 選單層級與項目 | 傳入 `upm-ui-helper` 參數 |
| :--- | :--- |
| 第 1 層：狀態／`超級省電 [唯讀]` | 無（由 `GFileMonitor` 事件自動刷新） |
| 第 1 層：自動模式／省電／自訂模式 | `mode <auto\|powersave\|custom>` |
| 第 2 層：核數（`1`/`2`/`4`） | `set-profile <p> cores <1\|2\|4>` |
| 第 2 層：頻率（`1.5`–`2.4 GHz`） | `set-profile <p> freq <kHz>` |
| 第 2 層：亮度（`2`/`3`/`5`/`7`/`9`） | `set-profile <p> bright <2\|3\|5\|7\|9>` |
| 第 2 層：還原預設 | `reset-profile <p>` |

| UPM 狀態 | 系統匣圖示名稱 | 意義 |
| :--- | :--- | :--- |
| `ac` | `ac-adapter` | 外接供電模式 |
| `normal` | `battery-good` | 正常放電模式 |
| `powersave` | `battery-low` | 省電模式 |
| `custom` | `power-profile-performance-symbolic` | 自訂模式（手動鎖定） |
| `ultra` | `battery-caution` | 超級省電強制鎖定 |
| `stopped` | `battery-missing` | 電池監控服務已停止 |

---

## 第四部分：選配核心加速器（`upm_mon.ko`）

### 4.1 瞬態壓降根因與電量精度物理極限
CM5 搭配高瞬態負載（如 4G 模組）時，18650 電池內阻可能引發毫秒級壓降，在
userspace Bash 來不及反應前即觸發 DA9091 CPU Halt。`upm_mon.ko` 於核心
Threaded IRQ 內即時施加暫態降頻以維持供電穩定。此模組不提升電量百分比精度：
Linux `axp20x_battery` 讀取 AXP228 `0xB9` 僅有 1% 整數解析度，誤差受限於電池
內阻與校準。

### 4.2 Kernel 與 Userspace 職責邊界及堆疊隔離
- **Kernel（`kernel/upm_mon/`）**：亞毫秒級 AXP228 `LOW_PWR_LVL1` IRQ 處
  理、暫態 `FREQ_QOS_MAX` 降頻與單次 `delayed_work` 自動恢復，以及
  `kobject_uevent_env(KOBJ_CHANGE)` 事件推送。
- **Userspace（`src/upm-cli.sh`）**：策略決策機、防抖、hooks、桌面通知、電
  源鍵 `0x36` 單一管理與三態閉環受控載入。
- **堆疊隔離**：`src/`、`tests/` 與預設 `install.sh` 永遠維持 100% 純 Bash
  與零編譯器相依；移除 `kernel/upm_mon/` 後 UPM 主體仍 100% 正常運作。

### 4.3 Sysfs 介面契約（`/sys/class/upm_mon/upm_mon0/`）與暫存器安全
- `api_version`（`0444`）：主.次版號（`1.0`），UPM 啟動時檢查主版號 `1`。
- `enable`（`0644`）：Safe-Start 預設 `0`，由 UPM 檢查通過後寫入 `1`。
- `throttle_freq_khz`（`0644`）：緊急降頻上限（kHz）。
- `hold_ms`（`0644`）：降頻維持與自動恢復延遲（ms）。
- `low_pwr_level_pct`（`0644`）：AXP228 `0xE6` Bits `[7:4]`（`5–20%`），卸
  載時自動還原初值；嚴禁觸碰 `0x31`（VOFF）與 `0x36`（PEK）。
- `status`（`0444`）：單行 `state=... alerts=... last_ts_ms=...`
  `last_reason=... seq=...`，供 Bash 單次讀取解析。
- `inject_test`（`0200`）：純軟體自測觸發器（不寫入任何 PMIC 暫存器）。

### 4.4 三層防掛機機制
1. **程式碼層**：使用公開 `<linux/mfd/axp20x.h>`、CM5 DT 機型檢查、
   Safe-Start `enable=0`、PM 休眠喚醒 notifier、`module_exit()` 嚴格逆序清
   理還原，並嚴禁使用 `rmmod -f`。
2. **受控載入與熔斷器**：絕不使用 `/etc/modules-load.d/`。改由
   `upm_batt_monitor.service`（`After=network.target ssh.service`）搭配
   `/var/lib/upm/kernel_mon.state`（`clean_ok` / `loading` / `running`）包裹
   `modprobe -b upm_mon`；任何異常中斷皆鎖死拒載並降級純 userspace，待人工執
   行 `sudo upm reset_kernel_mon` 恢復。於 `/boot/firmware/cmdline.txt` 行尾
   加 `modprobe.blacklist=upm_mon` 僅限已故障之緊急離線救機使用，嚴禁於日常測
   試修改。
3. **選配主機除錯**：開發期可自行啟用 `RuntimeWatchdogSec=14s`、`panic=10`
   或 `dtoverlay=ramoops`。

### 4.5 測試策略
- **離線 CI 測試**：`bash tests/run_tests.sh` 驗證語法、ShellCheck、80 字元
  上限、repo 無 `+x` 權限（含 `kernel/`、`ui/`）與離線 mock 案例
  （`tests/cases/test_kernel_mon.sh` TC1–TC6）。
- **CM5 實機手動測試**：`tests/manual/test_upm_mon_{load_unload,verify,`
  `functional}.sh`（`MT1`–`MT3`，權限 `0644`，不自動由 `run_tests.sh` 執行）
  驗證實機載卸循環、I2C 暫存器、降頻恢復與 `udevadm` 事件。
