# Plan: .NET (dotnet) uninstall script for macOS

Date: 2026-12-19
Target machine: macOS (Darwin 27.2.0), Apple Silicon (arm64), zsh

## 1. Goal

Create one script, `uninstall-dotnet-macos.sh`, that removes every .NET SDK, runtime, tool, cache, config file, installer leftover, package receipt, and shell profile line on this Mac.

The script repeats the cleanup done on 2026-12-19. It adds safety checks, a dry-run mode, backups, and verification. You can run it now, or after any future .NET install.

## 2. Scope

### 2.1 What the script removes

#### A. SDKs, runtimes, and tool managers

| Item | Path | Notes |
|---|---|---|
| dotnetup-managed SDKs and runtimes | `~/Library/Application Support/dotnetup` | Includes `dotnet/`, `downloadcache/`, manifest, config |
| dotnetup binary | `~/.dotnetup` | Binary and lock file |
| User-level .NET CLI state | `~/.dotnet` | Sentinels, telemetry, `tools/` |
| User-level SDK root (if present) | `~/.local/share/dotnet` | From other install methods |
| System .NET root | `/usr/local/share/dotnet` | Root-owned. Removed with sudo |
| System install location config | `/etc/dotnet` | Root-owned |
| System PATH entries | `/etc/paths.d/dotnet`, `/etc/paths.d/dotnet-cli-tools` | Root-owned |
| Homebrew dotnet casks and formulas (if present) | Detected by name | Removed with `brew uninstall` |
| Installer receipts | `pkgutil --pkgs` names starting `com.microsoft.dotnet.` | Removed with `pkgutil --forget` |

#### B. Caches, logs, and user data

| Item | Path | Default |
|---|---|---|
| NuGet package cache and config | `~/.nuget` | Remove. Skip with `--keep-nuget` |
| NuGet HTTP cache | `~/.local/share/NuGet` | Remove. Skip with `--keep-nuget` |
| NuGet app-support and cache folders | `~/Library/Application Support/NuGet`, `~/Library/Caches/NuGet` | Remove if present |
| Template cache | `~/.templateengine` | Remove |
| File-based app cache | `~/Library/Application Support/dotnet` | Remove |
| dotnet-script cache | `~/Library/Caches/dotnet-script` | Remove |
| Project data cache | `~/Library/Caches/dotnet-projectdata` | Remove |
| Other caches | `~/Library/Caches/dotnet`, `~/.cache/dotnet`, `~/.config/dotnet` | Remove if present |
| Crash reports | `~/Library/Logs/DiagnosticReports/dotnet-*` and `Retired/dotnet-*` | Remove |
| Preferences | `~/Library/Preferences/com.microsoft.dotnet*` | Remove if present |
| Temp files | `$TMPDIR` and `/tmp` items owned by you: `dotnet-*`, `.dotnet*`, `NuGetScratch*`, `MSBuildTemp*` | Remove |
| DotNetBrowser data | `~/Library/Application Support/DotNetBrowser` | Keep by default. Remove with `--include-dotnetbrowser` |

#### C. Installer leftovers

| Item | Path | Default |
|---|---|---|
| .NET installer folder | `~/Installers/microsoft/dotnet-installer` | Remove |
| Installer archives and scripts | `dotnet-sdk-*.pkg`, `dotnet-sdk-*.tar.gz`, `dotnet-install.sh`, `dotnet-core-uninstall*`, `dotnet-uninstall*` in `~/Downloads` and `~/Installers` (depth 3) | Remove after preview |

The `~/Installers/microsoft/powershell` folder is not touched.

#### D. Shell profile lines

Files checked:

- `~/.zshrc`
- `~/.zprofile`
- `~/.zshenv`
- `~/.zlogin`
- `~/.bash_profile`
- `~/.bashrc`
- `~/.bash_login`
- `~/.profile`

Lines removed:

1. The full `# dotnetup: begin` ... `# dotnetup: end` block.
2. The exact comment line `# .NET aliases`.
3. Any line that matches, case-insensitively: `dotnet`, `dotnetup`, `nuget`, or `MSBUILDDISABLENODEREUSE`.
4. Any line that sets `DOTNET_ROOT`, `NUGET_PACKAGES`, or `MSBUILD*`.

Before the edit, the script shows every line that will go. Each changed file gets a backup. Then the script runs `zsh -n` or `bash -n`. If the syntax check fails, the script restores the backup.

System profile files (`/etc/zshrc`, `/etc/zprofile`, `/etc/zshenv`, `/etc/profile`) are scanned and reported. The script does not edit them. None have dotnet lines today.

### 2.2 What the script never removes

- Project source code and Git repositories.
- `~/projects/.nuget` (82 MB) and `~/aims-shared/nuget` (968 KB). These are project folders.
- `obj/` and `bin/` folders in projects. Optional flag `--clean-projects` can remove them later.
- PowerShell (`com.microsoft.powershell`), VS Code, Visual Studio, Rider, or other apps.
- Shell history files (`~/.zsh_history`, `~/.zsh_sessions`). They are records, not config.
- Mono, Xamarin, or Android workloads outside the .NET SDK folders.
- Its own backup folders `~/.dotnet-cleanup-backup-*`.

## 3. Script interface

File: `~/projects/synthphonic/dotnet-tools/dotnet-cleanup/uninstall-dotnet-macos.sh`
Shell: `#!/bin/zsh`

| Flag | Effect |
|---|---|
| `-n`, `--dry-run` | Scan and print the full removal plan. Change nothing |
| `-y`, `--yes` | Skip the confirmation prompt |
| `--keep-nuget` | Keep `~/.nuget` and all NuGet caches |
| `--user-only` | Skip all sudo and system-level steps |
| `--no-system` | Alias for `--user-only` |
| `--include-dotnetbrowser` | Also remove `~/Library/Application Support/DotNetBrowser` |
| `--clean-projects [DIR]` | Also remove `obj/` and `bin/` folders under DIR. Default: `~/projects` |
| `--force` | Continue even when dotnet processes are running |
| `-h`, `--help` | Print usage and exit |

Examples:

```zsh
./uninstall-dotnet-macos.sh --dry-run
./uninstall-dotnet-macos.sh
./uninstall-dotnet-macos.sh --yes
./uninstall-dotnet-macos.sh --dry-run --keep-nuget
./uninstall-dotnet-macos.sh --user-only --yes
```

## 4. Execution flow

1. **Parse flags.** Load defaults. Set exit codes: 0 success, 1 error, 2 aborted by user or preflight failure.
2. **Preflight checks.**
   - Must run on macOS.
   - Must NOT run as root. If `EUID == 0`, exit and tell the user to run it as their normal user. The script calls `sudo` itself only for system paths.
   - If the system step is enabled, check that stdin is a terminal. The script prompts for sudo with `sudo -v` after the confirmation step and before any deletion. A missing password stops the run with nothing deleted.
   - Warn if a dotnet process is running: `dotnet`, `dotnetup`, `VBCSCompiler`, `MSBuild`, `MSBuildTaskHost`, `dotnet-script`. Abort unless `--force`. The user should quit VS Code, Rider, and terminals that run dotnet apps.
3. **Scan.** Build the removal list from the allowlist in section 2. Include only paths that exist. Measure each item with `du -sk`. Find matching profile lines. Find Homebrew dotnet packages. Find package receipts. Find installer files and temp files. Print a grouped report with sizes and a grand total.
4. **Dry run.** If `--dry-run`, print the plan and exit 0. No file changes.
5. **Confirm.** Print the total count and size. Ask `Proceed? [y/N]`. Anything except `y` or `yes` aborts with exit 2. `--yes` skips this step.
6. **Sudo check.** If system items exist and `--user-only` is not set, check for a terminal and run `sudo -v`. A failure aborts with exit 2 before any deletion.
7. **Back up profiles.** Copy every profile file that will change to `~/.dotnet-cleanup-backup-<YYYYMMDD-HHMMSS>/profiles/`. Save `removed-items.txt` and `run.log` in the same backup folder.
8. **Remove user-level items.** Delete each existing path with `rm -rf --`. Remove matched temp files and installer files. Remove crash reports with `find ... -delete`, limited to the DiagnosticReports folder.
9. **Remove Homebrew dotnet packages.** For each detected cask or formula whose name starts with `dotnet`, run `brew uninstall`. Log the result. A brew failure is a warning, not a fatal error.
10. **Edit profiles.** Write the filtered content. Run the syntax check. Restore the backup on failure. Print the diff.
11. **Remove system-level items (sudo).** If `--user-only` is not set and any system item exists:
    - `sudo rm -rf -- /usr/local/share/dotnet /etc/dotnet`
    - `sudo rm -f -- /etc/paths.d/dotnet /etc/paths.d/dotnet-cli-tools`
    - For each `com.microsoft.dotnet.*` receipt: `sudo pkgutil --forget <id>`
12. **Verify.** Check that every target path is gone. Check that receipts are 0. Check that a fresh non-interactive zsh cannot find `dotnet` or `dotnetup`. Check that grep finds no dotnet lines in profiles. Print pass or fail for each check.
13. **Summary.** Print removed count, freed space, backup folder, and any items kept on purpose. Print the reminder to open a new terminal. Exit 0.

## 5. Safety design

- **Explicit allowlist only.** Every path passed to `rm` comes from a fixed list in the script. The script never expands a glob in an `rm` path.
- **Path guard.** Before `rm -rf`, the script checks that the path is under `$HOME/`, is an exact system allowlist path, or is a user-owned temp item with an allowed dotnet temp name. A failed check refuses that removal and sets exit code 1.
- **No `set -e` on missing files.** The script uses `set -u`. A missing item is skipped, not an error. The script is idempotent: a second run reports nothing to remove and exits 0.
- **Sudo only for system paths.** All other work runs as the user. `sudo -v` runs before deletion. If it fails, nothing is deleted.
- **Backups and syntax checks.** Profile edits can be reverted from the backup folder.
- **No deletion of project folders.** Options stay off by default.
- **Logging.** The script writes its output to the terminal and to `run.log` in the backup folder.
- **Self-exclusion.** The backup folder and the script folder are never in the removal list.

## 6. Profile edit rules (detail)

The script filters each profile with `awk`:

- Lines from `# dotnetup: begin` through `# dotnetup: end` are dropped, including both marker lines.
- Lines whose lowercase text matches `dotnet`, `nuget`, or `msbuilddisablenodereuse` are dropped.
- Lines whose trimmed text equals `# .NET aliases` are dropped.
- All other lines stay in the same order.

Example from the 2026-12-19 cleanup:

- Removed: 10 lines (the `.NET aliases` block and the `dotnetup` block) from `~/.zshrc`.
- Backup: `~/.claude/jobs/7802ef1d/tmp/zshrc.before-dotnet-cleanup` (this was a one-off path, not the script backup).

## 7. Verification checks in the script

| Check | Pass condition |
|---|---|
| User-level paths | None exist |
| System paths | None exist (or skipped with `--user-only`) |
| Package receipts | `pkgutil --pkgs` has 0 `com.microsoft.dotnet.` entries |
| Fresh shell lookup | `zsh -c 'command -v dotnet'` prints nothing |
| dotnetup lookup | `command -v dotnetup` prints nothing |
| Profiles | No matching lines in the 8 profile files |
| Syntax | `zsh -n` and `bash -n` pass on every edited file |

`dotnet` may still show in the current terminal. The terminal loaded `PATH` and `DOTNET_ROOT` before the cleanup. A new terminal is clean.

## 8. Backups and rollback

Backup folder: `~/.dotnet-cleanup-backup-<YYYYMMDD-HHMMSS>/`

- `profiles/` holds copies of each changed profile file, with the same file name.
- `removed-items.txt` lists every removed path.
- `run.log` holds the full script output.

Rollback for profiles: copy the file back from `profiles/`.

Rollback for .NET itself: reinstall .NET. Deleted caches and SDKs cannot be restored from this backup.

The user can delete the backup folder when they are happy with the result.

## 9. Test plan

The machine is already clean. Test without risk:

1. **Syntax check:** `zsh -n uninstall-dotnet-macos.sh`.
2. **Clean-machine dry run:** `./uninstall-dotnet-macos.sh --dry-run` on this clean Mac. Expected: "nothing to remove", no changes, exit 0.
3. **Sandbox test:** create a fake home in a temp folder with fake `.dotnetup`, `.dotnet`, `.nuget`, `.templateengine`, Application Support folders, crash reports, installer folder, and profile files that contain dotnet blocks and aliases plus unrelated lines. Run with `HOME=<fake> ./uninstall-dotnet-macos.sh --user-only --yes`. Verify:
   - All fake dotnet items are gone.
   - Unrelated profile lines and unrelated files stay.
   - The dotnetup block and alias lines are gone.
   - Profile syntax check passes.
   - Unrelated fake files survive.
4. **Dry-run safety:** in a second fake home, run `--dry-run` and check that every file still exists.
5. **`--keep-nuget`:** fake `.nuget` and NuGet cache stay; other items go.
6. **Idempotency:** run the sandbox test twice. The second run exits 0 with "nothing to remove".
7. **Path guard:** confirm the script aborts if a removal path is outside `$HOME` and outside the system allowlist.
8. **System step:** run the same commands proven on 2026-12-19. Provide a `--dry-run` preview of the system items. The real system step needs a terminal for the sudo password. I will not test it with a real root change again on this clean machine.

## 10. Deliverables

```
~/projects/synthphonic/dotnet-tools/dotnet-cleanup/
  PLAN.md                     this plan
  uninstall-dotnet-macos.sh   the script
```

## 11. Defaults chosen (change before build if you want)

| Question | Default in this plan |
|---|---|
| Remove NuGet caches (`~/.nuget`, HTTP cache)? | Yes. `--keep-nuget` skips them |
| Remove installer archives from `~/Downloads` and `~/Installers`? | Yes, only known dotnet installer names |
| Remove `DotNetBrowser` folder? | No. Opt-in with `--include-dotnetbrowser` |
| Remove `obj/` and `bin/` project build folders? | No. Opt-in with `--clean-projects` |
| Remove project `.nuget` folders? | No, never |
| Remove shell history lines? | No, never |
| Homebrew dotnet casks and formulas? | Detect and remove if present |

## 12. Test results (2026-12-19)

| Test | Result |
|---|---|
| `zsh -n uninstall-dotnet-macos.sh` | Pass |
| Dry run on clean real machine | Pass. 0 items, exit 0, no files changed |
| Full run on clean real machine | Pass. Removed 2 test crash reports. Verification passed, exit 0 |
| Sandbox fake home: dry run | Pass. Plan listed all items. No files changed |
| Sandbox fake home: `--user-only --yes` | Pass. Removed 26 items. All fixture keeper files stayed. Syntax checks passed. Verification passed |
| Sandbox: `--keep-nuget` | Pass. All 4 NuGet paths stayed. Other items removed |
| Sandbox: `--clean-projects` and `--include-dotnetbrowser` | Pass. `obj/` and `bin/` removed. `node_modules/` and `.git/` items stayed |
| Sandbox: running process guard | Pass. Aborted with exit 2 without `--force`. `--force` proceeded |
| Sandbox: confirm prompt `n` and `y` | Pass. `n` aborts with exit 2 and no changes. `y` proceeds |
| Sandbox: fake `brew` command | Pass. Detected and removed `dotnet-sdk` cask and `dotnet` formula |
| Sourced path guard | Pass. Blocked `/etc/passwd`, `/usr/bin/rm`, `/etc`, `/`. Allowed HOME paths, system allowlist paths, and temp items |
| Malformed `dotnetup` block with no end marker | Pass. Only dotnet lines were dropped |

Note: the two crash reports came from a test copy of `/bin/sleep` named `dotnet`.
macOS stopped that copy, and it wrote `dotnet-*.ips` crash reports. The test backup
folder was deleted after the test.
