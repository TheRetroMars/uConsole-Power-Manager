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

This service uses zero CPU polling. It combines `udevadm` (`power_supply` and
`drm`) with `inotifywait` (`bl_power`) piped through a FIFO in `/run/upm/`.

### 1. Frequency Adjustment

The system listens for three event sources:
*   **a. Internal screen backlight power (`bl_power`)**: Monitored via
    `inotifywait -m -e modify "$bl_path/bl_power"`.
*   **b. Charger & external display (HDMI)**: Monitored via `udevadm`
    (`power_supply` and `drm` subsystems).
*   **c. Battery level changes**: Monitored via `udevadm` (`power_supply`).

#### 1.1 When to enter Power Save
When these rules are true and stay unchanged for `UPM_BATT_STATE_DEBOUNCE_SEC`
(default `5s`, range `1-60s`):
*   **a.** (`bl_power=4` `AND` no external screen) `OR`
    (Battery `<= 30%` `AND` no `low_battery_breakthrough`)
*   **b.** `AND` (Not charging)

#### 1.2 When to enter Normal Mode
When any rule is true and stays unchanged for `UPM_BATT_STATE_DEBOUNCE_SEC`
(default `5s`, range `1-60s`):
*   **a.** (`bl_power!=4` `OR` has external screen) `AND`
    (Battery `> 30%` `OR` `low_battery_breakthrough`)
*   **b.** `OR` (Battery state is `Charging` or `Full`)

#### 1.3 Power Save Actions
*   **1.3.1 Set Power Save Mode**: Apply `powersave` mode by setting
    `scaling_max_freq` to `1500000` (`1.5GHz`).
*   **1.3.2 Run Hook**: Execute `upm_hook_freq_powersave.sh`.

#### 1.4 Normal Mode Actions
*   **1.4.1 Restore Balance Mode**: Restore `scaling_max_freq` to
    `cpuinfo_max_freq` (fallback `2400000` / `2.4GHz`) and set
    `scaling_governor` to `ondemand`.
*   **1.4.2 Run Hook**: Execute `upm_hook_freq_restore.sh`.

### Logic Flow Chart

```text
 [ udevadm ]                [ inotifywait ]
(power_supply / drm)           (bl_power)
       \                        /
        +---> [ Named Pipe ] <-+
                     |
                     v
             [ Read Events ]
                     |
                     v
   +-----------------+-----------------+
   |                                   |
[ 1.1 Power Save ]               [ 1.2 Normal Mode ]
((bl_power=4 and No Ext)         ((bl_power!=4 or Has Ext)
         or                               and
  (Battery <= 30% and             (Battery > 30% or
   no breakthrough))               breakthrough))
        and                               or
  (Not Charging)                   (Charging / Full)
   |                                   |
   +-----------------+-----------------+
                     |
            [ Did state change? ]
                     | (Yes)
          ( Start debounce timer )
            (Default 5s, 1-60s)
                     | (Unchanged after timer)
                     v
   +-----------------+-----------------+
   |                                   |
[ 1.3 Power Save Action ]        [ 1.4 Normal Action ]
1.3.1 Set 1.5GHz (1500000)       1.4.1 Restore cpuinfo_max_freq
1.3.2 Run freq_powersave hook          (2.4GHz) + ondemand
                                 1.4.2 Run freq_restore hook
```

### 1.5 Decoupling and Testability
To test the rules easily without real hardware, the logic is put into a
side-effect-free (read-only) function named `upm_decide_target_state`.
Besides its four input arguments (`bl_power`, `has_ext`, `batt_cap`,
`is_charging`), it only checks whether `/var/lib/upm/low_battery_breakthrough`
exists. You can run `upm test_logic` to verify all combinations in
milliseconds without touching hardware.

### 1.6 System to User Notifications
Background services run as `root` and cannot directly talk to the desktop.
To launch desktop notifications or dialogs, `upm_notify_user`,
`upm_hook_hold_2s.sh`, and `upm_hook_short_press.sh` inject `WAYLAND_DISPLAY`,
`XDG_RUNTIME_DIR`, and `DBUS_SESSION_BUS_ADDRESS` via `sudo -u`. Before any
`sudo -u` injection, the fetched UID is strictly validated against active
`logind` sessions to prevent privilege escalation.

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

- **Manual Override Flags**: `/var/lib/upm/power_manual_override` and
  `/var/lib/upm/bright_manual_override` are written only on manual invocations
  (`UPM_INVOKE_MANUAL`) via `_atomic_write_flag()` (temp file + atomic
  `mv -f`) and restored automatically on boot.
- **Low-Battery Breakthrough**: When discharging at `<= 30%`, manually
  raising power or brightness creates `/var/lib/upm/low_battery_breakthrough`
  to allow temporary override. It is cleared automatically when charging
  resumes (`Charging` or `Full`).
- **Auto Brightness Adjustment**: Automatically dims internal screen
  brightness to `2` on low battery and bumps it back to `5` when charging.
- **Battery Level Hooks**: Crossing `50%`, `20%`, `10%`, or `5%` triggers
  `upm_hook_batt_{below,above}_{50,20,10,5}.sh` via `_run_hook()`.
- **Interruptible Debounce**: The debounce subshell traps `SIGTERM`/`SIGINT`
  to kill `$sleep_pid` immediately and checks `kill -0 "$monitor_pid"` before
  applying CPU changes so an exited monitor never leaves orphaned updates.
- **Event Listeners**:
  - `stdbuf -oL udevadm monitor --subsystem-match=power_supply`
    `--subsystem-match=drm`
  - `inotifywait -m -e modify "$bl_path/bl_power"`
- **Hardware Sysfs Paths**:
  - `/sys/devices/system/cpu/cpufreq/policy0`
  - `/sys/class/power_supply`
  - `/sys/class/backlight`
  - `/sys/class/graphics/fb0`
  - `/sys/class/drm/card*-HDMI-*/status`

---

## Part 3: FHS Deployment, Systemd Protection, and Uninstallation

### 3.1 FHS Deployment Paths & Upgrade Preservation
- `/usr/local/bin/upm`: Main CLI and dual-daemon script (`src/upm-cli.sh`).
- `/usr/local/bin/upm-uninstall`: Generated uninstaller script.
- `/opt/upm/upm.version`: Installed semantic version (`VERSION`).
- `/opt/upm/hooks/upm_hook_*.sh`: Lifecycle hooks (`short_press`, `hold_2s`,
  `hold_5s`, `hold_10s`, `freq_powersave`, `freq_restore`,
  `batt_{above,below}_{50,20,10,5}`). Upgrades display a `diff` preview and
  prompt before overwriting user-modified hooks.
- `/etc/upm/upm.conf`: User configuration (`conf/upm.conf`). Upgrades preserve
  existing files and save new defaults to `/etc/upm/upm.conf.new`.
- `/run/upm/`: Runtime lock files (`upm_power_key.lock`, `upm_battery.lock`)
  and event FIFOs (`*.fifo`).
- `/var/lib/upm/`: Persistent state flags (`power_manual_override`,
  `bright_manual_override`, `low_battery_breakthrough`).
- `/var/log/upm.log`: Runtime log file.
- `/etc/systemd/system/upm_{power_key,batt}_monitor.service`: Systemd units.
- `/etc/polkit-1/rules.d/99-upm-pishutdown.rules`: Polkit rule allowing the
  desktop user to run power-off and reboot without a password.
- `~/.local/fakebin/grep`: `pishutdown` HID workaround (`src/fakebin/grep`).

### 3.2 Systemd Crash-Loop Protection
Both `upm_power_key_monitor.service` and `upm_batt_monitor.service` define:
- `StartLimitIntervalSec=300` and `StartLimitBurst=5`
- `Restart=always` and `RestartSec=5`

### 3.3 Complete Uninstallation Parity (`upm-uninstall`)
`generate_uninstaller()` in `install.sh` maintains strict 1:1 removal parity.
Every file and directory deployed by `install.sh` or created at runtime is
stopped, disabled, and removed by `/usr/local/bin/upm-uninstall`.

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
它同樣不使用 CPU 輪詢，而是結合 `udevadm`（`power_supply` 與 `drm`）與
`inotifywait`（`bl_power`），透過 `/run/upm/` 的 FIFO 接收事件。

### 1. 調整頻率

系統監控三個事件來源：
*   **a. 內建螢幕背光電源（`bl_power`）**：透過
    `inotifywait -m -e modify "$bl_path/bl_power"` 監聽。
*   **b. 充電線插拔與外接螢幕（HDMI）**：透過 `udevadm` 監聽
    `power_supply` 與 `drm` 子系統。
*   **c. 電池電量改變**：透過 `udevadm` 監聽 `power_supply`。

#### 1.1 何時進入省電模式
當以下規則成立，且**維持 `UPM_BATT_STATE_DEBOUNCE_SEC`（預設 `5s`，
範圍 `1–60s`）未改變**：
*   **a.** (`bl_power=4` `AND` 沒有外接螢幕) `OR`
    (電量 `<= 30%` `AND` 無 `low_battery_breakthrough`)
*   **b.** `AND` (沒有在充電)

#### 1.2 何時回到正常模式
當以下任何規則成立，且**維持 `UPM_BATT_STATE_DEBOUNCE_SEC`（預設 `5s`，
範圍 `1–60s`）未改變**：
*   **a.** (`bl_power!=4` `OR` 有外接螢幕) `AND`
    (電量 `> 30%` `OR` 有 `low_battery_breakthrough`)
*   **b.** `OR` (電池狀態為 `Charging` 或 `Full`)

#### 1.3 省電模式動作
*   **1.3.1 設定省電模式**：套用 `powersave` 模式，將 `scaling_max_freq`
    設為 `1500000`（`1.5GHz`）。
*   **1.3.2 執行 Hook**：執行 `upm_hook_freq_powersave.sh`。

#### 1.4 正常模式動作
*   **1.4.1 恢復平衡模式**：將 `scaling_max_freq` 恢復為
    `cpuinfo_max_freq`（備援 `2400000` / `2.4GHz`），並將
    `scaling_governor` 設為 `ondemand`。
*   **1.4.2 執行 Hook**：執行 `upm_hook_freq_restore.sh`。

### 邏輯流程圖

```text
 [ udevadm ]                [ inotifywait ]
(電量/充電/HDMI)              (bl_power)
       \                        /
        +---> [ Named Pipe ] <-+
                     |
                     v
             [ 讀取事件 ]
                     |
                     v
   +-----------------+-----------------+
   |                                   |
[ 1.1 省電模式 ]                 [ 1.2 正常模式 ]
((bl_power=4 且 無外接)          ((bl_power!=4 或 有外接)
         或                               且
  (電量 <= 30% 且                  (電量 > 30% 或
   無 breakthrough))                有 breakthrough))
         且                               或
     (無充電)                      (Charging / Full)
   |                                   |
   +-----------------+-----------------+
                     |
             [ 狀態有改變嗎? ]
                     | (有)
             ( 啟動防抖計時 )
            (預設 5s，1-60s)
                     | (計時內無改變)
                     v
   +-----------------+-----------------+
   |                                   |
[ 1.3 省電動作 ]                 [ 1.4 正常動作 ]
1.3.1 設為 1.5GHz (1500000)      1.4.1 恢復 cpuinfo_max_freq
1.3.2 執行 freq_powersave hook         (2.4GHz) + ondemand
                                 1.4.2 執行 freq_restore hook
```

### 1.5 程式解耦與測試
為了解決硬體測試的困難，判斷邏輯被獨立成無副作用的唯讀函式
`upm_decide_target_state`。除 4 個參數（`bl_power`、`has_ext`、
`batt_cap`、`is_charging`）外，它僅讀取
`/var/lib/upm/low_battery_breakthrough` 是否存在。你可以透過
`upm test_logic` 在毫秒內驗證所有組合。

### 1.6 系統與使用者的桌面通知
背景服務以 `root` 執行，無法直接存取使用者桌面。`upm_notify_user`、
`upm_hook_hold_2s.sh` 與 `upm_hook_short_press.sh` 會透過 `sudo -u` 注入
`WAYLAND_DISPLAY`、`XDG_RUNTIME_DIR` 與 `DBUS_SESSION_BUS_ADDRESS`。
執行 `sudo -u` 注入前，必先向作用中的 `logind` session 嚴格驗證取得的
UID，以防止提權風險。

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

- **手動覆寫旗標**：`/var/lib/upm/power_manual_override` 與
  `/var/lib/upm/bright_manual_override` 僅於手動呼叫
  （`UPM_INVOKE_MANUAL`）時透過 `_atomic_write_flag()`（暫存檔 + 原子
  `mv -f`）寫入，並於開機時自動恢復。
- **低電量手動突破**：放電且電量 `<= 30%` 時，若手動提高效能或亮度，
  系統會建立 `/var/lib/upm/low_battery_breakthrough` 允許暫時覆寫；
  恢復充電（`Charging` 或 `Full`）時自動清除。
- **自動調整亮度**：低電量時自動將內建螢幕亮度降至 `2`，充電時回復至
  `5`。
- **電量門檻 Hooks**：跨越 `50%`、`20%`、`10%`、`5%` 時透過
  `_run_hook()` 觸發 `upm_hook_batt_{below,above}_{50,20,10,5}.sh`。
- **可中斷防抖**：防抖子行程攔截 `SIGTERM`/`SIGINT` 立即終止
  `$sleep_pid`，並於套用 CPU 設定前以 `kill -0 "$monitor_pid"` 確認監控
  行程仍存活，防止孤兒更新。
- **事件監聽命令**：
  - `stdbuf -oL udevadm monitor --subsystem-match=power_supply`
    `--subsystem-match=drm`
  - `inotifywait -m -e modify "$bl_path/bl_power"`
- **硬體 Sysfs 路徑**：
  - `/sys/devices/system/cpu/cpufreq/policy0`
  - `/sys/class/power_supply`
  - `/sys/class/backlight`
  - `/sys/class/graphics/fb0`
  - `/sys/class/drm/card*-HDMI-*/status`

---

## 第三部分：FHS 部署路徑、Systemd 保護與完整移除對齊

### 3.1 FHS 部署路徑與升級保留原則
- `/usr/local/bin/upm`：主 CLI 與雙背景服務腳本（`src/upm-cli.sh`）。
- `/usr/local/bin/upm-uninstall`：安裝程式生成的移除腳本。
- `/opt/upm/upm.version`：已安裝的語意化版本檔（`VERSION`）。
- `/opt/upm/hooks/upm_hook_*.sh`：生命週期 hooks（`short_press`、
  `hold_2s`、`hold_5s`、`hold_10s`、`freq_powersave`、`freq_restore`、
  `batt_{above,below}_{50,20,10,5}`）。升級時若偵測到使用者修改，會先顯示
  `diff` 並詢問確認後才覆寫。
- `/etc/upm/upm.conf`：使用者設定檔（`conf/upm.conf`）。升級時保留既
  有設定，並將新版預設值另存為 `/etc/upm/upm.conf.new`。
- `/run/upm/`：執行期鎖定檔（`upm_power_key.lock`、`upm_battery.lock`）
  與事件 FIFO（`*.fifo`）。
- `/var/lib/upm/`：持久化狀態旗標（`power_manual_override`、
  `bright_manual_override`、`low_battery_breakthrough`）。
- `/var/log/upm.log`：執行期日誌檔。
- `/etc/systemd/system/upm_{power_key,batt}_monitor.service`：Systemd
  服務設定檔。
- `/etc/polkit-1/rules.d/99-upm-pishutdown.rules`：允許桌面使用者免密碼
  執行關機與重開機的 Polkit 規則。
- `~/.local/fakebin/grep`：`pishutdown` HID 偵測繞過腳本
  （`src/fakebin/grep`）。

### 3.2 Systemd 崩潰迴圈保護
`upm_power_key_monitor.service` 與 `upm_batt_monitor.service` 皆設定：
- `StartLimitIntervalSec=300` 與 `StartLimitBurst=5`
- `Restart=always` 與 `RestartSec=5`

### 3.3 完整移除對齊（`upm-uninstall`）
`install.sh` 中的 `generate_uninstaller()` 維持嚴格 1:1 移除對齊原則：
凡是 `install.sh` 部署或 UPM 執行期建立的檔案與目錄，皆會由
`/usr/local/bin/upm-uninstall` 停止服務、停用並完整移除。
