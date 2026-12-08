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
    The services are enabled for boot (prompted to start immediately):
    1.  `upm_power_key_monitor.service`: Handles the power button events.
    2.  `upm_batt_monitor.service`: Handles battery monitoring and CPU scaling.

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
    Removes services, binaries, and `upm_mon.ko`, while preserving
    `/etc/upm/upm.conf` and `/opt/upm/hooks/` by default.

## 💻 CLI Commands

You can use the `upm` command in your terminal to control the system.

### Service Management
*   `upm enable` / `upm disable`: Turn auto-start on boot on or off.
*   `upm start` / `upm stop`: Start or stop the background services now.
*   `upm restart`: Restart the services (run this after changing settings).
*   `upm status`: Show current configuration, `upm_mon.ko`, and services.
*   `sudo upm reset_kernel_mon`: Reset `upm_mon` closed-loop state.
*   `sudo upm power [powersave|balance]`: Set CPU power mode manually.
*   `sudo upm bright [1-9|up|down]`: Adjust screen brightness manually.
*   `upm version`: Print installed UPM version.

### Development and Testing
*   `upm time <seconds>`: Set the long-press shutdown time (10 to 30 seconds).
*   `upm flash_test`: Test the screen backlight warning flash.
*   `upm dry_run_monitor_power_key`: Test power key monitor without shutdown.
*   `upm dry_run_monitor_battery`: Run battery monitor without real CPU changes.
    It will send desktop notifications to show what it is doing.
*   `upm test_logic <bl_power> <ext> <batt> <chg>`: Test the power save logic.
    You can use this to quickly test the rules without waiting for 5 seconds.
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
    安裝會啟用開機自啟（並詢問是否立即啟動）：
    1.  `upm_power_key_monitor.service`：負責處理電源鍵事件。
    2.  `upm_batt_monitor.service`：負責監控電池與調整 CPU 頻率。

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
    移除服務、程式與 `upm_mon.ko`，預設保留 `/etc/upm/upm.conf` 與
    `/opt/upm/hooks/`。

## 💻 CLI 指令操作

您可以在終端機輸入 `upm` 指令來控制系統。

### 服務管理
*   `upm enable` / `upm disable`：開啟或關閉開機自動啟動。
*   `upm start` / `upm stop`：立刻啟動或停止背景服務。
*   `upm restart`：重新啟動服務（更改設定後請執行這個指令）。
*   `upm status`：顯示設定、`upm_mon.ko` 與背景服務狀態。
*   `sudo upm reset_kernel_mon`：重置 `upm_mon` 三態閉環狀態檔。
*   `sudo upm power [powersave|balance]`：手動切換 CPU 效能模式。
*   `sudo upm bright [1-9|up|down]`：手動調整螢幕亮度。
*   `upm version`：顯示目前已安裝的 UPM 版本。

### 開發與測試
*   `upm time <seconds>`：設定長按強制關機的時間（10 到 30 秒）。
*   `upm flash_test`：測試螢幕背光閃爍的警告效果。
*   `upm dry_run_monitor_power_key`：測試按鍵監控，但不會真的關機。
*   `upm dry_run_monitor_battery`：測試電池監控，但不會真的改變 CPU 頻率。
    它會傳送桌面通知來顯示它正在做什麼。
*   `upm test_logic <bl_power> <ext> <batt> <chg>`：測試省電邏輯。
    您可以使用這個指令快速測試規則，不需要等待 5 秒鐘。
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
