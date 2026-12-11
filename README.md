# uConsole-Power-Manager

A lightweight, event-driven background service for ClockworkPi uConsole. It
fixes the power button long-press freeze issue.

[點擊此處跳轉至中文版說明](#中文版說明-traditional-chinese)

## ✨ Features

*   **For CM5 Only**: Built specifically for the ClockworkPi uConsole CM5.
*   **CPU Frequency Scaling**: Auto downclocks CPU when battery is low or
    screen is off to save power.
*   **Safe Screen Control**: Hardware-level screen sleep that prevents Wayland
    desktop freezes.
*   **Zero CPU Polling**: Event-driven design uses 0% CPU in the background.
*   **Visual Warning**: Flashes the backlight before a forced shutdown to
    prevent accidental data loss.

## 🛠️ Installation and Removal

**System Requirements:** Debian/Ubuntu with root access.
The install script prompts (`[Y/n]`) to install missing packages (`evtest`,
`i2c-tools`, `inotify-tools`, `mako-notifier`, `libnotify-bin`).

*   **Quick Install (Pure Bash):**
    ```bash
    sudo bash install.sh
    ```
    The installer also prompts (`[Y/n]`) to build and enable the optional
    `upm-tray` right-side system tray icon (`systemd --user`, zero `sudoers`;
    uses `pkexec` + Polkit).
    The services are enabled for boot (prompted to start immediately):
    1.  `upm_power_key_monitor.service`: Handles the power button events.
    2.  `upm_batt_monitor.service`: Handles battery monitoring and profiles.

*   **Optional Kernel Monitor (CM5, 4KB page-size kernel):**
    ```bash
    sudo bash install.sh --with-kernel-mon
    ```
    Or install standalone later via `sudo bash install_kernel_mon.sh`.
    Default `sudo bash install.sh` stays 100% pure Bash.

*   **Uninstall:**
    ```bash
    sudo upm-uninstall
    ```
    Removes services, binaries, `upm-tray`, and `upm_mon.ko`, while preserving
    `/etc/upm/{upm,profiles}.conf` and `/opt/upm/hooks/` by default.

## 💻 CLI Commands

You can use the `upm` command in your terminal to control the system.

### Service Management
*   `upm enable` / `upm disable`: Turn auto-start on boot on or off.
*   `upm start` / `upm stop`: Start or stop the background services now.
*   `upm restart`: Restart the services (and `upm-tray.service` if installed).
*   `upm status`: Show current configuration, `upm_mon.ko`, and services.
*   `sudo upm reset_kernel_mon`: Reset `upm_mon` closed-loop state.
*   `sudo upm mode [auto|powersave|custom]`: Set Layer 2 operating mode.
*   `sudo upm set-profile <p> <k> <v>`: Edit profile (`ac|normal|powersave|`
    `custom`) key (`cores|freq|bright`).
*   `sudo upm reset-profile <p>`: Reset one profile to factory defaults.
*   `sudo upm power [powersave|balance|normal]`: Compatibility alias for
    `upm mode` (`powersave` -> `powersave`, `balance|normal` -> `auto`).
*   `sudo upm bright [2-9|up|down]`: Adjust screen brightness (syncs to active
    profile in `profiles.conf`; blocked while `ultra` mode is active).
*   `upm version`: Print installed UPM version.

### Development and Testing
*   `upm time <seconds>`: Set the long-press shutdown time (10 to 30 seconds).
*   `upm flash_test`: Test the screen backlight warning flash.
*   `upm dry_run_monitor_power_key`: Test power key monitor without shutdown.
*   `upm dry_run_monitor_battery`: Run battery monitor without real CPU changes.
    It will send desktop notifications to show what it is doing.
*   `upm test_logic <bl> <ext> <batt> <chg> [ultra] [locked]`: Test the
    3-layer power policy matrix offline without waiting for debounce.
*   `bash tests/run_tests.sh`: Run offline syntax, lint, and mock tests.
*   `sudo bash tests/manual/test_upm_mon_{load_unload,verify,functional}.sh`:
    Run CM5 on-device manual tests for `upm_mon.ko` (not auto-run).

## ⚙️ Configuration

The main configuration file is `/etc/upm/upm.conf`.
You can edit it with a text editor.

*   **`UPM_ENABLE_DEBUG`**: Enable verbose debug logs (`"true"`/`"false"`).
*   **`UPM_LONG_PRESS_SEC`**: Power button hold time before shutdown (10-30s).
*   **`UPM_BATT_STATE_DEBOUNCE_SEC`**: Debounce delay for CPU scaling (1-60s).
*   **`UPM_ENABLE_KERNEL_MON`**: Kernel monitor (`"auto"`/`"true"`/`"false"`).
*   **`UPM_BATT_CAP_LOW`**: Auto powersave threshold while discharging (`30`).
*   **`UPM_ULTRA_*`**: Read-only ultra-powersave hysteresis (`10%` dischg,
    `4%` enter / `6%` exit chg) and targets (`1` core, `1500000`, bright `2`).
*   **`UPM_UI_LANG`**: System tray language (`"auto"`, `"en"`, or `"zh_TW"`).

Per-mode cores, frequency, and brightness (`ac`, `normal`, `powersave`,
`custom`) are stored in `/etc/upm/profiles.conf` (editable via `upm` or the
system tray; `ultra` is read-only and controlled by `/etc/upm/upm.conf`).

### System Tray UI (`upm-tray`, Optional)

Click the UPM icon in the right `wf-panel-pi` system tray to open the
2-level menu:

- **Level 1 (Status & Quick Switch)**:
  - 2 read-only status lines (current mode, cores/freq, brightness).
  - Quick switch: `Auto`, `Powersave`, `Custom`.
  - Profile submenus: `Configure: AC Power`, `Normal`, `Powersave`, `Custom`.
  - 1 read-only summary line for `Ultra [Read-Only]`.
- **Level 2 (Profile Settings)**:
  - Directly pick Cores (`1`/`2`/`4`), Freq (`1.5`–`2.4 GHz`),
    Bright (`2`/`3`/`5`/`7`/`9`), or `Reset Defaults`.
- **Service Control**:
  `systemctl --user status upm-tray.service`
  `systemctl --user restart upm-tray.service`

| UPM State | Tray Icon Name | Meaning |
| :--- | :--- | :--- |
| `ac` | `ac-adapter` | External AC power active |
| `normal` | `battery-good` | Normal battery discharge |
| `powersave` | `battery-low` | Powersave mode active |
| `custom` | `power-profile-performance-symbolic` | Custom user profile locked |
| `ultra` | `battery-caution` | Ultra low-battery lock |
| `stopped` | `battery-missing` | Battery monitor stopped |

> Warning: Always run `sudo upm restart` after editing `/etc/upm/upm.conf`.

## 🪝 Hook Scripts

The system uses Hook scripts so you can easily run your own code.
The default scripts are in `/opt/upm/hooks/`.

### Power Key Hooks
*   `upm_hook_short_press.sh`: Runs when you press the power button shortly.
*   `upm_hook_hold_2s.sh`: Runs when you hold the power button for 2 seconds.
*   `upm_hook_hold_5s.sh`: Runs when you hold the button for 5 seconds.
*   `upm_hook_hold_10s.sh`: Runs when you hold the button for 10 seconds.

### Performance Hooks
*   `upm_hook_freq_powersave.sh`: Runs when the system enters power save mode.
*   `upm_hook_freq_restore.sh`: Runs when the system returns to normal mode.
*   `upm_hook_voltage_sag.sh`: Runs on `upm_mon.ko` voltage-sag throttle.

### Battery Level Hooks
Default templates are pre-installed in `/opt/upm/hooks/` and run when the
battery crosses each level (supports 50%, 20%, 10%, 5%):
*   `upm_hook_batt_below_20.sh`: Runs once when battery drops below 20%.
*   `upm_hook_batt_above_50.sh`: Runs once when battery goes above 50%.

## 🐛 Debugging

If you need to fix problems, you can use these commands:

1.  **Enable Debug Logs**:
    Run `sudo upm enable_debug_msg`. The system will log all hardware status.
2.  **View Live Logs**:
    Use `journalctl` to see the background system logs:
    *   For the power key: `sudo journalctl -u upm_power_key_monitor.service -f`
    *   For the battery: `sudo journalctl -u upm_batt_monitor.service -f`
3.  **Disable Debug Logs**:
    Run `sudo upm disable_debug_msg` to turn off the detailed logs.

---

# 中文版說明 (Traditional Chinese)

專為 ClockworkPi uConsole 設計的輕量級、事件驅動背景服務。它解決了長按電源鍵
會造成系統當機的問題。

## ✨ 核心特色

*   **CM5 專屬架構**：專為搭載 CM5 核心的 ClockworkPi uConsole 開發。
*   **動態降頻省電**：在低電量或螢幕關閉時自動調降 CPU 頻率，延長續航。
*   **安全螢幕控制**：硬體層級的螢幕休眠切換，徹底避免 Wayland 圖形崩潰。
*   **零輪詢佔用**：全事件驅動設計，背景服務監聽時維持 0% CPU 效能消耗。
*   **視覺防呆警告**：強制關機前會閃爍背光，防止誤觸造成未存檔資料遺失。

## 🛠️ 安裝與移除

**系統需求：** Debian/Ubuntu，需要 root 權限。
安裝腳本缺件時會提示（`[Y/n]`）安裝需要的套件 (`evtest`, `i2c-tools`,
`inotify-tools`, `mako-notifier`, `libnotify-bin`)。

*   **快速安裝（純 Bash）：**
    ```bash
    sudo bash install.sh
    ```
    安裝程式另會以 `[Y/n]` 詢問是否編譯並啟用選配 `upm-tray` 右側系統匣圖示
    （`systemd --user`、零 `sudoers`，採 `pkexec`＋Polkit）。
    安裝會啟用開機自啟（並詢問是否立即啟動）：
    1.  `upm_power_key_monitor.service`：負責處理電源鍵事件。
    2.  `upm_batt_monitor.service`：負責監控電池與套用效能設定檔。

*   **選配核心模組（限 CM5 與 4KB 頁大小核心）：**
    ```bash
    sudo bash install.sh --with-kernel-mon
    ```
    亦可事後獨立執行 `sudo bash install_kernel_mon.sh`。
    預設 `sudo bash install.sh` 維持 100% 純 Bash。

*   **移除：**
    ```bash
    sudo upm-uninstall
    ```
    移除服務、程式、`upm-tray` 與 `upm_mon.ko`，預設保留
    `/etc/upm/{upm,profiles}.conf` 與 `/opt/upm/hooks/`。

## 💻 CLI 指令操作

您可以在終端機輸入 `upm` 指令來控制系統。

### 服務管理
*   `upm enable` / `upm disable`：開啟或關閉開機自動啟動。
*   `upm start` / `upm stop`：立刻啟動或停止背景服務。
*   `upm restart`：重新啟動背景服務（若已安裝則同步重啟 `upm-tray.service`）。
*   `upm status`：顯示設定、`upm_mon.ko` 與背景服務狀態。
*   `sudo upm reset_kernel_mon`：重置 `upm_mon` 三態閉環狀態檔。
*   `sudo upm mode [auto|powersave|custom]`：設定第二層運作模式。
*   `sudo upm set-profile <p> <k> <v>`：編輯模式（`ac|normal|powersave|`
    `custom`）之 `cores`/`freq`/`bright`。
*   `sudo upm reset-profile <p>`：將指定模式還原出廠預設值。
*   `sudo upm power [powersave|balance|normal]`：相容別名（`powersave`
    轉導 `powersave`、`balance|normal` 轉導 `auto`）。
*   `sudo upm bright [2-9|up|down]`：手動調整螢幕亮度（同步回寫當下模式至
    `profiles.conf`；處於 `ultra` 超級省電時鎖定拒寫）。
*   `upm version`：顯示目前已安裝的 UPM 版本。

### 開發與測試
*   `upm time <seconds>`：設定長按強制關機的時間（10 到 30 秒）。
*   `upm flash_test`：測試螢幕背光閃爍的警告效果。
*   `upm dry_run_monitor_power_key`：測試按鍵監控，但不會真的關機。
*   `upm dry_run_monitor_battery`：測試電池監控，但不會真的改變 CPU 頻率。
    它會傳送桌面通知來顯示它正在做什麼。
*   `upm test_logic <bl> <ext> <batt> <chg> [ultra] [locked]`：離線測試三層
    優先權與遲滯策略，不需等待防抖秒數。
*   `bash tests/run_tests.sh`：執行離線語法、靜態分析與 mock 測試。
*   `sudo bash tests/manual/test_upm_mon_{load_unload,verify,functional}.sh`：
    於 CM5 實機手動測試 `upm_mon.ko`（不會由 `run_tests.sh` 自動執行）。

## ⚙️ 設定檔

主要的設定檔在 `/etc/upm/upm.conf`。
您可以使用文字編輯器來修改它。

*   **`UPM_ENABLE_DEBUG`**：開啟詳細除錯日誌（`"true"`/`"false"`）。
*   **`UPM_LONG_PRESS_SEC`**：長按電源鍵觸發關機的秒數（10–30 秒）。
*   **`UPM_BATT_STATE_DEBOUNCE_SEC`**：CPU 降頻防抖延遲（1–60 秒）。
*   **`UPM_ENABLE_KERNEL_MON`**：選配核心監控（`"auto"`/`"true"`/`"false"`）。
*   **`UPM_BATT_CAP_LOW`**：自動省電低電量門檻（預設 `30`）。
*   **`UPM_ULTRA_*`**：超級省電遲滯門檻（放電 `<10%`、充電 `<4%` 進入／
    `>=6%` 解除）與唯讀目標（`1` 核、`1500000`、亮度 `2`）。
*   **`UPM_UI_LANG`**：系統匣語系（`"auto"`、`"en"` 或 `"zh_TW"`）。

各可編輯模式（`ac`、`normal`、`powersave`、`custom`）之核數、頻率與亮度儲存於
`/etc/upm/profiles.conf`（可透過 `upm` 或系統匣調整；`ultra` 唯讀）。

### 右側系統匣介面（`upm-tray`，選用）

點擊右側 `wf-panel-pi` 系統匣內的 UPM 圖示開啟 2 層選單：

- **第 1 層（狀態與模式快切）**：
  - 2 行唯讀狀態（目前模式、核數／頻率、亮度）。
  - 模式快切：`自動模式`、`省電`、`自訂模式`。
  - 模式設定入口：`設定: 外接供電`、`正常放電`、`省電`、`自訂模式`。
  - 1 行 `超級省電 [唯讀]` 參數摘要。
- **第 2 層（模式參數設定）**：
  - 展開任一模式後直接點選核數（`1`/`2`/`4`）、頻率
    （`1.5`–`2.4 GHz`）、亮度（`2`/`3`/`5`/`7`/`9`）或 `還原預設`。
- **服務管理**：
  `systemctl --user status upm-tray.service`
  `systemctl --user restart upm-tray.service`

| UPM 狀態 | 系統匣圖示名稱 | 意義 |
| :--- | :--- | :--- |
| `ac` | `ac-adapter` | 外接供電模式 |
| `normal` | `battery-good` | 正常放電模式 |
| `powersave` | `battery-low` | 省電模式 |
| `custom` | `power-profile-performance-symbolic` | 自訂模式（手動鎖定） |
| `ultra` | `battery-caution` | 超級省電強制鎖定 |
| `stopped` | `battery-missing` | 電池監控服務已停止 |

> 警告：修改 `/etc/upm/upm.conf` 後，請務必執行 `sudo upm restart`。

## 🪝 Hook 腳本

系統使用 Hook 腳本機制，讓您可以輕鬆執行自己的程式碼。
預設的腳本放在 `/opt/upm/hooks/` 資料夾中。

### 電源鍵 Hooks
*   `upm_hook_short_press.sh`：短按電源鍵時執行。
*   `upm_hook_hold_2s.sh`：按住電源鍵 2 秒時執行。
*   `upm_hook_hold_5s.sh`：按住電源鍵 5 秒時執行。
*   `upm_hook_hold_10s.sh`：按住電源鍵 10 秒時執行。

### 效能 Hooks
*   `upm_hook_freq_powersave.sh`：系統進入省電模式時執行。
*   `upm_hook_freq_restore.sh`：系統回到正常模式時執行。
*   `upm_hook_voltage_sag.sh`：`upm_mon.ko` 觸發低壓降頻時執行。

### 電池電量 Hooks
安裝時已在 `/opt/upm/hooks/` 預先部署預設範本，電池跨過各門檻時會執行
（支援 50%, 20%, 10%, 5%）：
*   `upm_hook_batt_below_20.sh`：電池電量低於 20% 時執行一次。
*   `upm_hook_batt_above_50.sh`：電池電量高於 50% 時執行一次。

## 🐛 除錯

如果您需要解決問題，可以使用以下指令：

1.  **開啟詳細日誌**：
    執行 `sudo upm enable_debug_msg`。系統會記錄所有的硬體狀態。
2.  **查看即時日誌**：
    使用 `journalctl` 來查看背景系統日誌：
    *   電源鍵日誌：`sudo journalctl -u upm_power_key_monitor.service -f`
    *   電池日誌：`sudo journalctl -u upm_batt_monitor.service -f`
3.  **關閉詳細日誌**：
    執行 `sudo upm disable_debug_msg` 來關閉詳細的日誌輸出。
