# Agent Development Rules & Architectural Charter for uConsole-Power-Manager (UPM)

<project_identity>
## 1. Project Overview & Core Philosophy
- **Name**: `uConsole-Power-Manager` (`upm`)
- **Tagline**: A lightweight, event-driven power key, battery, CPU frequency, and runtime brightness manager for ClockworkPi uConsole (CM5) running Raspberry Pi OS (Wayland / `systemd`).
- **Core Philosophy**:
  1. **Pure Native Stack & Zero-Polling Efficiency**:
     - Pure Native Bash: Lightweight GNU Bash scripts interacting directly with Linux input, AXP228 I2C, sysfs, `systemd`, Polkit, and Wayland primitives (see §2 and `DESIGN.md` Part 1–3).
     - Isolated Opt-in C Modules: `src/`, `tests/`, and default `install.sh` MUST remain 100% Pure Native Bash with zero compiler or external language dependencies; `kernel/upm_mon/` (Kbuild) and `ui/upm_tray/` (GTK3/AppIndicator SNI tray) are isolated opt-in C directories whose removal MUST leave core UPM 100% operational.
     - Event-Driven Zero-Polling: Both background daemons MUST react to kernel, input, udev, and inotify events over FIFOs (`/run/upm/*.fifo`), never via background polling loops.
  2. **Dual-Sided UX Mandate**:
     - **User UX (Zero Burden & Hardware Safety)**: Reliable software replacement for the CM5 AXP228 10-second shutdown freeze, visual 5-second backlight flash warning before forced power-off, non-destructive config/hook upgrades, and emergency manual override during low battery.
     - **Developer UX / DX (Self-Explanatory)**: Maximum readability and lowest cognitive load for developers and AI assistants. All file names, function names, configuration keys, and log messages must be explicit, plain, and immediately understandable at a glance.
</project_identity>

<strict_stack_boundaries>
## 2. Technology Stack & Zero-Dependency Boundaries
- **Runtime**: GNU Bash (`#!/bin/bash` with mandatory `set -euo pipefail`, except the transparent `src/fakebin/grep` shim) on Raspberry Pi OS (Debian/Ubuntu with `systemd` and Wayland desktop).
- **Optional C Modules (`kernel/upm_mon/`, `ui/upm_tray/` only)**: Isolated opt-in local-compiled C (`install_kernel_mon.sh` for Kbuild; opt-in `install.sh` prompt for `ui/upm_tray/`); never required by `src/`, `tests/`, or default headless `install.sh`.
- **Allowed System Primitives** (see `DESIGN.md` Part 1–3):
  - Hardware, Events & Services: `evtest`, AXP228 I2C (`i2cget`/`i2cset`, CM5 only), Linux sysfs, `udevadm`, `inotifywait`, `stdbuf`, `systemd`/`loginctl` (including cgroup v2 `systemctl set-property --runtime user.slice AllowedCPUs`), `modprobe`/`modinfo`/`depmod`, Polkit/`pkexec` (zero `sudoers`, zero custom groups), and `shutdown`.
  - Desktop, Integration & Coreutils: `sudo -u` Wayland/D-Bus injection, `notify-send`/`mako`, `pishutdown` (with `fakebin/grep`), optional USM integration, and standard GNU coreutils/text utilities.
- **Absolute Prohibitions**:
  - FORBIDDEN: Adding Python, Node.js, Perl, Ruby, Go, or Rust runtime dependencies to `src/` or `install.sh`.
  - FORBIDDEN: `package.json`, `requirements.txt`, `node_modules`, or external third-party daemon frameworks.
  - FORBIDDEN: Background `sleep` polling loops for power key, battery, charger, or backlight monitoring.
  - FORBIDDEN: Writing to AXP228 I2C register `0x36` on non-CM5 hardware, or exiting `upm_monitor_power_key` without restoring `ORIG_I2C_VAL` in the `EXIT` trap.
  - FORBIDDEN: Setting executable (`+x`) permissions on files inside `src/`, `tests/`, `kernel/`, or `ui/` in the repository; `install.sh` and `install_kernel_mon.sh` are the single source of truth for deployment permissions.
</strict_stack_boundaries>

<developer_ux_and_naming_rules>
## 3. Developer UX (DX) & Self-Explanatory Naming Conventions
Every AI Agent contributing to this repository MUST uphold these naming disciplines:
1. **Repository File Map** (see `DESIGN.md` Part 3 for deployed FHS paths and hooks):
   - **Docs & Meta**: `AGENTS.md` (English-only), `DESIGN.md` & `README.md` (bilingual EN/ZH), `VERSION`, and `LICENSE`.
   - **Installers, Config, Polkit & Systemd**: `install.sh` (root installer + `upm-uninstall` generator), `install_usm.sh` (non-root USM helper), `install_kernel_mon.sh` (opt-in local Kbuild installer), `conf/upm.conf`, `conf/profiles.conf`, `polkit/org.uconsole.upm.policy`, `systemd/{upm_power_key_monitor,upm_batt_monitor,upm-tray}.service`, and `systemd/upm-tray.desktop`.
   - **`src/` (stored `0644`)**: `src/upm-cli.sh` (thin CLI entrypoint), `src/lib/*.sh` (sourced pure Bash modules; no shebang/`set -euo pipefail`), `src/upm-ui-helper.sh` (Polkit-restricted whitelist helper), `src/i18n/{en,zh_TW}.sh` (UI language bundles deployed to `/opt/upm/i18n/`), `src/hooks/upm_hook_*.sh` (lifecycle hooks), and `src/fakebin/grep` (`pishutdown` HID workaround).
   - **`ui/upm_tray/` (stored `0644`)**: Optional GTK3 + `libayatana-appindicator3` right-side SNI system tray C module (`upm_tray_core.{h,c}`, `upm_tray.c`, `test_upm_tray.c`, `Makefile`) run via `systemd --user` (`upm-tray.service`).
   - **`kernel/upm_mon/` (stored `0644`)**: Optional CM5 Linux kernel C module (`upm_mon.c`, `Makefile`) for millisecond-level voltage-sag throttling.
   - **`tests/` (stored `0644`)**: Pure Bash offline mock test suite (`tests/run_tests.sh`, `tests/lib/`, `tests/mocks/`, `tests/cases/`) plus CM5 on-device manual tests (`tests/manual/`, 80-char compliant, never auto-executed by `run_tests.sh`).
2. **Function Naming**: `upm_cmd_*` (runtime user/auto control commands), `upm_*` (core CLI, monitors, pure decision logic, cleanup handlers), and `_*` (private internal helpers). Strictly prohibit ambiguous or cryptic abbreviations.
3. **Configuration & Variable Naming**:
   - All user configuration keys in `conf/upm.conf` MUST use `UPPER_SNAKE_CASE` prefixed with `UPM_` (`UPM_ENABLE_DEBUG`, `UPM_LONG_PRESS_SEC`, `UPM_BATT_STATE_DEBOUNCE_SEC`, `UPM_ENABLE_KERNEL_MON`).
   - Script constants MUST use `readonly` `UPPER_SNAKE_CASE`.
   - Function-scoped variables MUST be declared with `local`.
4. **Line Wrapping & Character Limit Standards**:
   - **`AGENTS.md` Natural Language Wrapping Exception**: `AGENTS.md` adopts natural language wrapping (semantic line breaks per sentence or clause) for fluid reading and contextual coherence.
   - **Strict 80-Character Limit Everywhere Else**: All other files across the repository (including `src/`, `tests/`, `install*.sh`, `conf/upm.conf`, `DESIGN.md`, `README.md`, and comments) MUST strictly adhere to a maximum of 80 characters per line (`kernel/upm_mon/` follows 80-column Linux kernel style checked via `checkpatch.pl`).
   - **Allowed Exceptions**: Unbreakable URLs and continuous literal strings that cannot be split safely.
5. **English-Only Invariant for `AGENTS.md`**:
   - `AGENTS.md` MUST strictly and exclusively be authored in English to maintain cross-agent comprehension and global developer consistency.
</developer_ux_and_naming_rules>

<architectural_invariants>
## 4. Immutable Architectural Invariants (DO NOT COMPROMISE)
Every AI agent writing or refactoring code for this project MUST strictly uphold these non-negotiable invariants:

1. **FHS Compliance & Clean Uninstallation** (see `DESIGN.md` Part 3): All deployed artifacts MUST follow FHS, and every system/runtime artifact created by `install.sh`, `install_kernel_mon.sh`, or UPM runtime (including `/opt/upm/lib`, `/opt/upm/i18n`, `/opt/upm/upm-tray`, `~/.config/systemd/user/upm-tray.service`, `~/.config/autostart/upm-tray.desktop`, `/usr/local/libexec/upm-ui-helper`, `/usr/share/polkit-1/actions/org.uconsole.upm.policy`, `/lib/modules/<kver>/extra/upm_mon.ko`, `/opt/upm/upm-mon.version`, and `/var/lib/upm/kernel_mon.state`) MUST have a matching removal command in `generate_uninstaller()`, with the explicit exception of user configuration (`/etc/upm/upm.conf`, `/etc/upm/profiles.conf`) and hooks (`/opt/upm/hooks/`), which `upm-uninstall` preserves by default. Early-boot module loading via `/etc/modules-load.d/` is strictly forbidden.
2. **Dual-Service Event-Driven Zero-Polling** (see `DESIGN.md` Part 1–2 & 4): Both daemons MUST block on FIFO-piped kernel/input/udev/inotify events (`evtest --grab` for power key; `udevadm` for battery/DRM/optional `upm_mon` + dual `inotifywait` for backlight and `/run/upm/{ext_display_sleep,mode_reload}`); periodic background polling loops are strictly forbidden, including kernel-side `hrtimer`/`delayed_work` voltage polling (only a one-shot post-throttle recovery timer is permitted in `upm_mon.ko`).
3. **CM5 Exclusivity, AXP228 Takeover & `EVIOCGRAB` Lock Safety** (see `DESIGN.md` Part 1):
   - `install.sh` and `upm_monitor_power_key()` MUST verify `"Compute Module 5"` before disabling AXP228 reg `0x36` (`0x53`). **CRITICAL RISK**: While disabled, kernel panic or daemon crash leaves no hardware power-off fallback without a battery pull; `ORIG_I2C_VAL` MUST always be backed up before mutation and restored in `upm_power_key_cleanup()` on `EXIT`.
   - `upm_power_key_monitor.service` holds an exclusive `EVIOCGRAB` lock on `axp221-pek`; installers and interactive tests MUST check for locks and stop the service before grabbing the device.
   - `upm_mon.ko` `module_init` MUST verify the `"Compute Module 5"` device-tree model (returning `-ENODEV` otherwise), access AXP228 `regmap` exclusively via public `<linux/mfd/axp20x.h>`, perform all allowlisted threshold writes via masked `regmap_update_bits()` (and `regmap_write_bits()` on `PM_POST_SUSPEND` resume re-apply) with strict-order teardown and register restoration in `module_exit`, and NEVER touch `0x31` (VOFF) or `0x36` (PEK).
4. **Safe Timer, Debounce & Backlight Restoration Traps** (see `DESIGN.md` Part 1–2): `upm_kill_timer_safely()` MUST verify child ownership (`ppid == $$`) before `kill`/`wait` (CWE-829); debounce subshells MUST trap `SIGTERM SIGINT` and verify monitor liveness (`kill -0 "$monitor_pid"`); `upm_backlight_flash()` MUST trap `SIGTERM SIGINT` and restore original `fb0/blank` and `bl_power`.
5. **Pure Decision Logic, Atomic State & 3-Layer Priority** (see `DESIGN.md` Part 2):
   - `upm_decide_target_state()` MUST remain pure and side-effect-free (taking 6 inputs: `bl_power`, `has_ext`, `batt_cap`, `is_charging`, `ultra_active`, `locked_mode`; reading no sysfs or state files and NEVER reading `/sys/class/upm_mon/`, testable via `upm test_logic`).
   - Persistent Layer 2 mode (`/var/lib/upm/active_mode`) and editable profiles (`/etc/upm/profiles.conf`, parsed via pure `key=value` whitelist and NEVER `source`d) MUST be written atomically (`mkdir -p`, `${file}.tmp.${BASHPID:-$$}`, `chmod 0644`, `mv -f`). Legacy `low_battery_breakthrough` and `*_manual_override` flags are retired and superseded by Layer 2/3 priority (`4%/6%/10%/30%` hysteresis, treating both `Charging` and `Full` as charging).
6. **Hook Execution & Wayland/D-Bus Injection Security** (see `DESIGN.md` Part 1–2): All hooks MUST run via `_run_hook()` (verifying `-f`/`-x`, bounded by `timeout 30`), and any root service injecting Wayland/D-Bus env via `sudo -u` MUST validate the target UID against active `logind` sessions first.
7. **Systemd Crash-Loop Protection & Bash Static Hygiene**:
   - Both systemd units MUST define `StartLimitIntervalSec=300` and `StartLimitBurst=5` alongside `Restart=always` and `RestartSec=5`.
   - All executable scripts MUST enable `set -euo pipefail` (except the transparent `src/fakebin/grep` shim and sourced libraries `src/lib/*.sh`, `src/i18n/*.sh`) and pass `bash -n`, `shellcheck`, and `bash tests/run_tests.sh` with zero errors and zero warnings.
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
   - Changes under `kernel/upm_mon/` MUST additionally pass `checkpatch.pl`, local Kbuild compilation with `cleanup_module` ABI offset alignment (tested baseline: `6.12.62-v8+`), and CM5 on-device `insmod`/`rmmod` stress checks via `tests/manual/` (`KASAN`/`lockdep` are optional advanced checks).
2. **Test Integrity (Foundation Invariant)**:
   - Never weaken, skip, or bypass verification checks to make code appear green. Report any hardware-only checks that could not be executed in the current environment explicitly.
3. **No Inline Script Injection**:
   - Avoid opaque inline eval/script injection commands; keep verification transparent and reproducible.
4. **Repository Permission Invariants**:
   - Do NOT commit `+x` permissions on files under `src/`, `tests/`, `kernel/`, or `ui/` (enforced by `tests/run_tests.sh`); `install.sh` and `install_kernel_mon.sh` apply deployed target permissions (`/usr/local/bin/upm`, `/usr/local/bin/upm-uninstall`, `/usr/local/libexec/upm-ui-helper`, `/opt/upm/upm-tray`, `/opt/upm/hooks/*.sh`, `~/.local/fakebin/grep`, `/lib/modules/<kver>/extra/upm_mon.ko`).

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
   - `install.sh` MUST preserve existing `/etc/upm/upm.conf` and `/etc/upm/profiles.conf` and prompt before overwriting modified hooks, clearly logging every action taken.
3. **Truthful, Deterministic State**:
   - Never report false success or silently ignore sysfs/I2C write failures. Log errors explicitly and log clamping decisions when user inputs exceed hardware bounds.
</user_respect_and_non_intrusive_ux>
