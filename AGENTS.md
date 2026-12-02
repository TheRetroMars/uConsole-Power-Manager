# Agent Development Rules & Architectural Charter for uConsole-Power-Manager (UPM)

<project_identity>
## 1. Project Overview & Core Philosophy
- **Name**: `uConsole-Power-Manager` (`upm`)
- **Tagline**: A lightweight, event-driven power key, battery, CPU frequency, and runtime brightness manager for ClockworkPi uConsole (CM5) running Raspberry Pi OS (Wayland / `systemd`).
- **Core Philosophy**:
  1. **Pure Native Stack & Zero-Polling Efficiency**:
     - STRICTLY FORBIDDEN: Introducing external language runtimes (Python, Node.js, Go, Rust) or third-party package managers (`npm`, `pip`, `cargo`).
     - Pure Native Standards: GNU Bash scripts interacting directly with Linux input (`evtest`), AXP228 PMIC I2C (`i2cget`/`i2cset`), `udevadm`, `inotifywait`, Linux sysfs (`cpufreq`, `power_supply`, `backlight`, `graphics/fb0`, `drm`), `systemd`, Polkit, and `mako`/`notify-send`.
     - Event-Driven Architecture: Both background daemons MUST react to kernel/input/udev/inotify events over FIFOs (`/run/upm/*.fifo`), never via background polling loops.
  2. **Dual-Sided UX Mandate**:
     - **User UX (Zero Burden & Hardware Safety)**: Reliable software replacement for the CM5 AXP228 10-second shutdown freeze, visual 5-second backlight flash warning before forced power-off, non-destructive config/hook upgrades, and emergency manual override during low battery.
     - **Developer UX / DX (Self-Explanatory)**: Maximum readability and lowest cognitive load for developers and AI assistants. All file names, function names, configuration keys, and log messages must be explicit, plain, and immediately understandable at a glance.
</project_identity>

<strict_stack_boundaries>
## 2. Technology Stack & Zero-Dependency Boundaries
- **Runtime**: GNU Bash (`#!/bin/bash` with mandatory `set -euo pipefail`, except the transparent `src/fakebin/grep` shim) on Raspberry Pi OS (Debian/Ubuntu with `systemd` and Wayland desktop).
- **Allowed System Primitives**:
  - Hardware & Input: `evtest` (`--grab` / `EVIOCGRAB` on `axp221-pek`), `i2cget`/`i2cset` (bus 3, addr `0x34`, reg `0x36` on CM5 only), Linux sysfs (`/sys/devices/system/cpu/cpufreq/policy0`, `/sys/class/power_supply`, `/sys/class/backlight`, `/sys/class/graphics/fb0`, `/sys/class/drm/card*-HDMI-*/status`).
  - Events & Services: `udevadm monitor`, `inotifywait`, `stdbuf`, `systemctl`, `journalctl`, Polkit (`/etc/polkit-1/rules.d/`), `shutdown`.
  - Desktop & Notifications: `sudo -u` Wayland/D-Bus injection, `notify-send`, `mako`, `pishutdown` (with `~/.local/fakebin/grep` workaround), optional USM integration (`~/.local/bin/usm-cli.sh screen-switch`).
  - Standard GNU coreutils / text utilities (`awk`, `sed`, `grep`, `find`, `mkfifo`, `timeout`, `pgrep`, `ps`, `getent`, `diff`, `tr`).
- **Absolute Prohibitions**:
  - FORBIDDEN: Adding Python, Node.js, Perl, Ruby, Go, or Rust runtime dependencies to `src/` or `install.sh`.
  - FORBIDDEN: `package.json`, `requirements.txt`, `node_modules`, or external third-party daemon frameworks.
  - FORBIDDEN: Background `sleep` polling loops for power key, battery, charger, or backlight monitoring.
  - FORBIDDEN: Writing to AXP228 I2C register `0x36` on non-CM5 hardware, or exiting `upm_monitor_power_key` without restoring `ORIG_I2C_VAL` in the `EXIT` trap.
  - FORBIDDEN: Setting executable (`+x`) permissions on files inside `src/` or `tests/` in the repository; `install.sh` is the single source of truth for deployment permissions.
</strict_stack_boundaries>

<developer_ux_and_naming_rules>
## 3. Developer UX (DX) & Self-Explanatory Naming Conventions
Every AI Agent contributing to this repository MUST uphold these naming disciplines:
1. **Repository File Map**:
   - `AGENTS.md`: AI development rules and architectural invariants (English-only).
   - `DESIGN.md`: Bilingual (EN / Traditional Chinese) system architecture and design specification.
   - `README.md`: Bilingual (EN / Traditional Chinese) user documentation, CLI reference, and installation guide.
   - `VERSION`: Semantic version string installed to `/opt/upm/upm.version`.
   - `LICENSE`: Project license.
   - `install.sh`: Root standalone installer (hardware/dependency/lock checks, Polkit rules, FHS file install, config/hook preservation, `fakebin/grep`, systemd units, `upm-uninstall` generator, optional USM install).
   - `install_usm.sh`: Non-root helper script that installs `uConsole-Screen-Manager` (USM) if not already installed.
   - `conf/upm.conf`: Default configuration template installed to `/etc/upm/upm.conf`.
   - `src/upm-cli.sh`: Main CLI tool and dual-daemon implementation installed to `/usr/local/bin/upm`.
   - `src/hooks/upm_hook_*.sh`: Lifecycle hook templates (`short_press`, `hold_2s`, `hold_5s`, `hold_10s`, `freq_powersave`, `freq_restore`, `batt_{above,below}_{50,20,10,5}`) installed to `/opt/upm/hooks/`.
   - `src/fakebin/grep`: `pishutdown` HID keyboard detection workaround installed to `~/.local/fakebin/grep`.
   - `systemd/upm_power_key_monitor.service` & `systemd/upm_batt_monitor.service`: System-level systemd units installed to `/etc/systemd/system/`.
   - `tests/`: Pure Bash offline mock test suite (`tests/run_tests.sh`, `tests/lib/test_helper.sh`, `tests/mocks/*`, `tests/cases/test_*.sh`), all stored as `0644`.
2. **Function Naming**:
   - `upm_cmd_*`: Runtime user/auto control commands (`upm_cmd_power`, `upm_cmd_bright`).
   - `upm_*`: Core CLI commands, monitors, pure decision logic, and cleanup handlers (e.g., `upm_monitor_power_key`, `upm_monitor_battery`, `upm_decide_target_state`, `upm_read_hardware_sensors`, `upm_evaluate_system_state`, `upm_apply_system_state`, `upm_check_and_fire_battery_hooks`, `upm_backlight_flash`, `upm_device_sleep_or_resume`, `upm_notify_user`, `upm_kill_timer_safely`, `upm_power_key_cleanup`, `upm_batt_cleanup`).
   - `_*`: Private internal helper functions (e.g., `_atomic_write_flag`, `_run_hook`, `_ensure_upm_state_dir`, `_upm_handle_manual_override`, `_get_backlight_path`, `_get_fb_path`, `_get_batt_path`, `_get_current_brightness`).
   - Strictly prohibit ambiguous or cryptic abbreviations.
3. **Configuration & Variable Naming**:
   - All user configuration keys in `conf/upm.conf` MUST use `UPPER_SNAKE_CASE` prefixed with `UPM_` (`UPM_ENABLE_DEBUG`, `UPM_LONG_PRESS_SEC`, `UPM_BATT_STATE_DEBOUNCE_SEC`).
   - Script constants MUST use `readonly` `UPPER_SNAKE_CASE`.
   - Function-scoped variables MUST be declared with `local`.
4. **Line Wrapping & Character Limit Standards**:
   - **`AGENTS.md` Natural Language Wrapping Exception**: `AGENTS.md` adopts natural language wrapping (semantic line breaks per sentence or clause) for fluid reading and contextual coherence.
   - **Strict 80-Character Limit Everywhere Else**: All other files across the repository (including `src/`, `tests/`, `install*.sh`, `conf/upm.conf`, `DESIGN.md`, `README.md`, and comments) MUST strictly adhere to a maximum of 80 characters per line.
   - **Allowed Exceptions**: Unbreakable URLs and continuous literal strings that cannot be split safely.
5. **English-Only Invariant for `AGENTS.md`**:
   - `AGENTS.md` MUST strictly and exclusively be authored in English to maintain cross-agent comprehension and global developer consistency.
</developer_ux_and_naming_rules>

<architectural_invariants>
## 4. Immutable Architectural Invariants (DO NOT COMPROMISE)
Every AI agent writing or refactoring code for this project MUST strictly uphold these non-negotiable invariants:

1. **FHS Compliance & Complete Uninstallation**:
   - Core executables and hooks MUST reside in `/opt/upm/`, configuration in `/etc/upm/`, CLI entrypoint in `/usr/local/bin/upm`, runtime locks/FIFOs in `/run/upm/`, persistent state flags in `/var/lib/upm/`, systemd units in `/etc/systemd/system/`, and Polkit rules in `/etc/polkit-1/rules.d/`.
   - Every file or directory created or copied by `install.sh` or UPM runtime MUST have a corresponding removal command in `generate_uninstaller()` within `install.sh`.
2. **Dual-Service Event-Driven Zero-Polling Architecture**:
   - `upm_power_key_monitor.service` MUST listen via `evtest --grab` on `axp221-pek` piped through `$POWER_KEY_FIFO_PATH`.
   - `upm_batt_monitor.service` MUST listen concurrently via `stdbuf -oL udevadm monitor --subsystem-match=power_supply --subsystem-match=drm` and `inotifywait -m -e modify "$bl_path/bl_power"` piped through `$BATT_FIFO_PATH`.
   - Periodic background polling loops are strictly forbidden.
3. **CM5 Hardware Exclusivity, AXP228 Takeover & `EVIOCGRAB` Lock Safety**:
   - Both `install.sh` (`check_hardware`) and `upm_monitor_power_key()` MUST verify `"Compute Module 5"` in `/proc/device-tree/model`.
   - Because CM5 power-control pin changes cause the AXP228 default 10-second hard power-off to fail to cut power completely and freeze the system, `upm_monitor_power_key()` disables it via `i2cset -f -y 3 0x34 0x36 0x53` and takes over via software shutdown (`upm_hook_hold_10s.sh`). **CRITICAL RISK**: While disabled, the system lacks a hardware power-off fallback; if the kernel panics or the user-space daemon crashes, the user cannot power off without a hard battery pull. `ORIG_I2C_VAL` MUST always be backed up before mutation and restored in `upm_power_key_cleanup()` on `EXIT`.
   - `upm_power_key_monitor.service` holds an exclusive `EVIOCGRAB` lock on `axp221-pek`; installers and interactive tests MUST check for locks and stop the service before grabbing the device.
4. **Safe Timer, Debounce & Backlight Restoration Traps**:
   - `upm_kill_timer_safely()` MUST verify `ppid == $$` before `kill` and `wait` on `$TIMER_PID` to prevent killing reused PIDs (CWE-829) and leaving zombie processes.
   - Debounce subshells in `upm_apply_system_state()` MUST trap `SIGTERM SIGINT` and verify monitor liveness (`kill -0 "$monitor_pid"`) before applying CPU state.
   - `upm_backlight_flash()` MUST trap `SIGTERM SIGINT` and restore original `fb0/blank` and `bl_power` values so interrupting the 5-second warning never leaves a black screen.
5. **Decoupled Decision Logic, Atomic State & Low-Battery Breakthrough**:
   - `upm_decide_target_state()` MUST remain a side-effect-free (read-only) decision function (reading only `$FILE_PATH_LOW_BATT_BREAKTHROUGH`), testable via `upm test_logic <bl_power> <has_ext> <batt_cap> <is_charging>`.
   - Manual override flags (`/var/lib/upm/power_manual_override`, `/var/lib/upm/bright_manual_override`) MUST ONLY be written on manual invocations (`UPM_INVOKE_MANUAL`) using `_atomic_write_flag()` (write temp file + atomic `mv -f`).
   - Manual power/brightness overrides during low battery (`<= 30%`, discharging) create `/var/lib/upm/low_battery_breakthrough`, which MUST be cleared when charging begins.
   - Charging detection MUST treat both `Charging` and `Full` battery states as charging.
6. **Hook Execution Safety & Root-to-User Wayland/D-Bus Injection Security**:
   - All hook scripts MUST be executed through `_run_hook()` (verifying existence and executable bit, bounded by `timeout 30 bash "$hook_path" &`).
   - Background services run as `root`; any hook or helper injecting `WAYLAND_DISPLAY`, `XDG_RUNTIME_DIR`, or `DBUS_SESSION_BUS_ADDRESS` via `sudo -u` (`upm_notify_user`, `upm_hook_hold_2s.sh`, `upm_hook_short_press.sh`) MUST strictly validate the fetched UID against active `logind` sessions before executing `sudo` injection to prevent privilege escalation.
   - `install.sh` MUST preserve existing `/etc/upm/upm.conf` (saving new defaults to `/etc/upm/upm.conf.new`) and prompt with a diff before overwriting user-modified hooks.
7. **Systemd Crash-Loop Protection & Bash Static Hygiene**:
   - Both systemd units MUST define `StartLimitIntervalSec=300` and `StartLimitBurst=5` alongside `Restart=always` and `RestartSec=5`.
   - All scripts MUST enable `set -euo pipefail` (except the transparent `src/fakebin/grep` shim) and pass `bash -n`, `shellcheck`, and `bash tests/run_tests.sh` with zero errors and zero warnings.
   - When editing exit traps (`upm_power_key_cleanup`, `upm_batt_cleanup`), disable abort-on-error (`set +e`), guard potentially unset variables with `${VAR:-}`, and guard expected non-zero commands with `|| true`.
</architectural_invariants>

<agent_execution_discipline>
## 5. Agent Behavioral Rules & Operational Governance

### 5.1 Autonomous Execution Boundaries & Modification Consent Gate
1. **Strict Prohibition on Proactive Skill Loading**:
   - The agent is STRICTLY FORBIDDEN from proactively reading, viewing, or loading any `SKILL.md` files under any circumstances unless the user explicitly names and commands that specific skill in their immediate prompt.
2. **Source Code Modification Consent Gate**:
   - Whenever an error, bug, or refactoring requirement is identified that necessitates changing existing repository files, the agent MUST NOT immediately call file modification tools.
   - The agent MUST first report a structured proposal detailing:
     1. Exact symptom and root cause with clickable file and line links.
     2. Side-effect and impact assessment on other modules (including USM integration when relevant).
     3. Concrete proposed unified diff preview aligned to exact line numbers.
     4. Post-change verification and test plan.
   - The agent MUST halt and await explicit user approval before making any edits.
   - **No Overwriting Existing Files**: When updating an existing file, ALWAYS use targeted edit tools (`edit_file`). Overwriting an existing file wholesale with `write_file` is STRICTLY FORBIDDEN.
3. **No Unsolicited Version Control Mutations**:
   - The agent is STRICTLY FORBIDDEN from running version control mutation commands (`git commit`, `git push`, `git checkout`, `git branch`, `git reset`, etc.) unless the user explicitly commands it in their immediate prompt.
4. **No Speculative Feature Drift**:
   - Never introduce speculative features or unrequested refactors outside the agreed scope.
5. **Mandatory Use of Built-in Tools (Main Agent & All Subagents)**:
   - The main agent AND every invoked subagent MUST strictly prioritize platform built-in tools (`read_file`, `edit_file`, `write_file`, etc.) for all file inspections, readings, creations, and edits.
   - Running shell/bash commands (`cat`, `grep`, `sed`, `awk`, `find`, `wc`) for basic file reading or content manipulation is STRICTLY FORBIDDEN whenever built-in tools can perform the task.
   - Whenever invoking a subagent, the parent prompt MUST explicitly instruct the subagent to use built-in tools only for file reads/edits.
   - `run_command` is reserved strictly for running syntax/lint checks (`bash -n`, `shellcheck`), the mock test suite (`bash tests/run_tests.sh`), installer/service commands (`sudo bash install.sh`, `systemctl`), logic tests (`upm test_logic`), or system diagnostics that built-in tools cannot perform.

### 5.2 Verification & Execution Security Invariants
1. **Mandatory Verification on Every Change**:
   - Every script change MUST pass `bash tests/run_tests.sh` (which enforces `bash -n`, `shellcheck`, 80-character line checks on scripts/configs, and all mock/edge-case tests), plus `upm test_logic` matrix verification for state-decision changes.
   - Hardware, I2C, `evtest`, hook, or installer changes also require an on-device verification checklist (including `upm dry_run_monitor_power_key` and `upm dry_run_monitor_battery` after stopping active services).
2. **Test Integrity (Foundation Invariant)**:
   - Never weaken, skip, or bypass verification checks to make code appear green. Report any hardware-only checks that could not be executed in the current environment explicitly.
3. **No Inline Script Injection**:
   - Avoid opaque inline eval/script injection commands; keep verification transparent and reproducible.
4. **Repository Permission Invariants**:
   - Do NOT commit `+x` permissions on files under `src/` or `tests/`; `install.sh` applies `chmod +x` on deployed targets (`/usr/local/bin/upm`, `/usr/local/bin/upm-uninstall`, `/opt/upm/hooks/*.sh`, `~/.local/fakebin/grep`).

### 5.3 Release Discipline & Documentation Sync
1. **Root-Cause Fixes Only (Zero Bug Masking)**:
   - NEVER propose configuration workarounds that mask an underlying code bug as a primary fix. Identify and fix the root cause first.
2. **Bilingual Documentation Sync**:
   - Any CLI command, configuration key, hook, or lifecycle change MUST be synchronized across both the English and Traditional Chinese sections of `README.md` and `DESIGN.md`.
3. **Commit Message Standards**:
   - Follow Conventional Commits format:
     - **Title**: Max 50 characters, imperative mood (`type(scope): subject`).
     - **Blank Line**: Exactly one empty line between title and body.
     - **Body**: Bulleted list (`- `), max 70 characters per line.
     - **Test Labels**: Each verified check on its own `Test: ` line.
</agent_execution_discipline>

<user_respect_and_non_intrusive_ux>
## 6. User Respect, Truthful State & Non-Intrusive UX Charter
Every AI agent and contributor must uphold these core UX disciplines:

1. **No Presumed Assumptions (Evidence-Grounded Diagnosis)**:
   - Ground every root-cause claim in exact source lines and runtime logs (`journalctl -u upm_power_key_monitor.service`, `journalctl -u upm_batt_monitor.service`, `/var/log/upm.log`). Explicitly separate verified facts from unverified hypotheses.
2. **Non-Intrusive Upgrades & Safe Defaults**:
   - `install.sh` MUST preserve existing `/etc/upm/upm.conf` and prompt before overwriting modified hooks, clearly logging every action taken.
3. **Truthful, Deterministic State**:
   - Never report false success or silently ignore sysfs/I2C write failures. Log errors explicitly and log clamping decisions when user inputs exceed hardware bounds.
</user_respect_and_non_intrusive_ux>
