#!/bin/zsh
#
# uninstall-dotnet-macos.sh
#
# Remove .NET (dotnet) SDKs, runtimes, tools, caches, config, installer
# leftovers, package receipts, and shell profile lines from a Mac.
#
# Run as your normal user, from Terminal.app or iTerm2. The script calls
# sudo itself for the root-owned system paths. Do not run it with sudo.
#
# See PLAN.md in the same folder for the full design.
#
# Exit codes: 0 success, 1 error, 2 aborted or preflight failed.

set -u

VERSION="1.0.0"

EXIT_OK=0
EXIT_ERR=1
EXIT_ABORT=2

# Root-owned paths this script may touch. Exact matches only.
SYSTEM_ALLOWLIST=(
  /usr/local/share/dotnet
  /etc/dotnet
  /etc/paths.d/dotnet
  /etc/paths.d/dotnet-cli-tools
)

PROC_NAMES=(dotnet dotnetup VBCSCompiler MSBuild MSBuildTaskHost dotnet-script)

# ---------- defaults (changed by parse_args) ----------
DRY_RUN=0
ASSUME_YES=0
KEEP_NUGET=0
USER_ONLY=0
INCLUDE_DOTNETBROWSER=0
FORCE=0
CLEAN_PROJECTS=0
PROJECTS_DIR=""

# ---------- runtime state ----------
BACKUP_DIR=""
LOG_FILE=""
TOTAL_KB=0
TOTAL_COUNT=0
REMOVED_COUNT=0
REMOVE_FAILED=0
PROFILE_FAILED=0
GUARD_FAILED=0
BREW_FAILED=0
PKGUTIL="pkgutil"

DOTNET_PATHS=()
NUGET_PATHS=()
CACHE_PATHS=()
INSTALLER_DIRS=()
PROFILE_FILES=()
CRASH_FILES=()
PREF_FILES=()
TEMP_FILES=()
INSTALLER_FILES=()
PROJECT_TARGETS=()
BREW_CASKS=()
BREW_FORMULAS=()
RECEIPTS=()
RUNNING_PROCS=()
CHANGED_PROFILES=()

PROFILE_AWK=$(cat <<'AWK'
function is_dotline(s,   l) {
  l = tolower(s)
  if (l ~ /dotnet|nuget|msbuilddisablenodereuse/) return 1
  if (s ~ /^[[:space:]]*#[[:space:]]*\.NET aliases[[:space:]]*$/) return 1
  return 0
}
{ lines[NR] = $0; n = NR }
END {
  i = 1
  while (i <= n) {
    if (lines[i] ~ /^[[:space:]]*#[[:space:]]*dotnetup: begin[[:space:]]*$/) {
      j = i + 1
      while (j <= n && lines[j] !~ /^[[:space:]]*#[[:space:]]*dotnetup: end[[:space:]]*$/) j++
      if (j <= n) {
        for (k = i; k <= j; k++) drop[k] = 1
        i = j + 1
        continue
      }
    }
    i++
  }
  for (i = 1; i <= n; i++) {
    if (drop[i] || is_dotline(lines[i])) {
      if (mode == "removed") printf "%d: %s\n", i, lines[i]
    } else if (mode == "keep") {
      print lines[i]
    }
  }
}
AWK
)

# ---------- small output helpers ----------

usage() {
  cat <<'EOF'
Usage: uninstall-dotnet-macos.sh [options]

Remove .NET SDKs, runtimes, tools, caches, config, installer leftovers,
package receipts, and shell profile lines on macOS.

Options:
  -n, --dry-run                Scan and print the removal plan. Change nothing.
  -y, --yes                    Skip the confirmation prompt.
      --keep-nuget             Keep ~/.nuget and the NuGet caches.
      --user-only              Skip sudo and all system-level steps.
      --no-system              Alias for --user-only.
      --include-dotnetbrowser  Also remove ~/Library/Application Support/DotNetBrowser.
      --clean-projects [DIR]   Also remove obj/ and bin/ folders under DIR.
                               Default DIR: ~/projects.
      --force                  Continue even when dotnet processes are running.
  -h, --help                   Print this help and exit.

Examples:
  ./uninstall-dotnet-macos.sh --dry-run
  ./uninstall-dotnet-macos.sh
  ./uninstall-dotnet-macos.sh --yes
  ./uninstall-dotnet-macos.sh --dry-run --keep-nuget
  ./uninstall-dotnet-macos.sh --user-only --yes

Exit codes: 0 success, 1 error, 2 aborted or preflight failed.
EOF
}

warn() {
  print -u2 -r -- "WARN: $*"
}

abort() {
  print -u2 -r -- "$*"
  exit "$EXIT_ABORT"
}

disp_path() {
  local p="$1"
  print -r -- "${p/#$HOME/~}"
}

human_kb() {
  local kb="${1:-0}"
  awk -v kb="$kb" 'BEGIN {
    if (kb >= 1073741824) { printf "%.1f TB", kb / 1073741824; exit }
    if (kb >= 1048576)    { printf "%.1f GB", kb / 1048576; exit }
    if (kb >= 1024)       { printf "%.1f MB", kb / 1024; exit }
    if (kb > 0)           { printf "%d KB", kb; exit }
    printf "0 B"
  }'
}

path_kb() {
  local kb
  kb=$(du -sk "$1" 2>/dev/null | awk '{print $1}')
  [[ -n "$kb" ]] || kb=0
  print -r -- "$kb"
}

# ---------- argument parsing ----------

parse_args() {
  while (( $# > 0 )); do
    case "$1" in
      -n|--dry-run)             DRY_RUN=1 ;;
      -y|--yes)                 ASSUME_YES=1 ;;
      --keep-nuget)             KEEP_NUGET=1 ;;
      --user-only|--no-system)  USER_ONLY=1 ;;
      --include-dotnetbrowser)  INCLUDE_DOTNETBROWSER=1 ;;
      --force)                  FORCE=1 ;;
      --clean-projects)
        CLEAN_PROJECTS=1
        if (( $# > 1 )) && [[ "$2" != -* ]]; then
          PROJECTS_DIR="$2"
          shift
        fi
        ;;
      --clean-projects=*)
        CLEAN_PROJECTS=1
        PROJECTS_DIR="${1#--clean-projects=}"
        ;;
      -h|--help)
        usage
        exit "$EXIT_OK"
        ;;
      *)
        print -u2 -r -- "Unknown option: $1"
        usage >&2
        exit "$EXIT_ABORT"
        ;;
    esac
    shift
  done

  if (( CLEAN_PROJECTS )) && [[ -z "$PROJECTS_DIR" ]]; then
    PROJECTS_DIR="$HOME/projects"
  fi
}

# ---------- preflight ----------

collect_running_procs() {
  RUNNING_PROCS=()
  local n out line
  for n in "${PROC_NAMES[@]}"; do
    out=$(pgrep -x -l "$n" 2>/dev/null) || true
    if [[ -n "$out" ]]; then
      while IFS= read -r line; do
        [[ -n "$line" ]] && RUNNING_PROCS+=("$line")
      done <<< "$out"
    fi
  done
}

preflight() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    abort "ERROR: This script supports macOS only."
  fi
  if (( EUID == 0 )); then
    abort "ERROR: Do not run this script with sudo or as root. Run it as your normal user. The script calls sudo itself for system paths."
  fi
  if [[ -z "${HOME:-}" || "$HOME" == "/" ]]; then
    abort "ERROR: HOME is not set or is '/'. Refusing to run."
  fi
  if [[ ! -d "$HOME" ]]; then
    abort "ERROR: HOME does not exist: $HOME"
  fi
  if [[ -x /usr/sbin/pkgutil ]]; then
    PKGUTIL=/usr/sbin/pkgutil
  else
    PKGUTIL=pkgutil
  fi
  collect_running_procs
}

# ---------- collectors ----------

collect_static_paths() {
  DOTNET_PATHS=(
    "$HOME/Library/Application Support/dotnetup"
    "$HOME/.dotnetup"
    "$HOME/.dotnet"
    "$HOME/.local/share/dotnet"
    "$HOME/.templateengine"
    "$HOME/Library/Application Support/dotnet"
  )

  NUGET_PATHS=()
  if (( ! KEEP_NUGET )); then
    NUGET_PATHS=(
      "$HOME/.nuget"
      "$HOME/.local/share/NuGet"
      "$HOME/Library/Application Support/NuGet"
      "$HOME/Library/Caches/NuGet"
    )
  fi

  CACHE_PATHS=(
    "$HOME/Library/Caches/dotnet-script"
    "$HOME/Library/Caches/dotnet-projectdata"
    "$HOME/Library/Caches/dotnet"
    "$HOME/.cache/dotnet"
    "$HOME/.config/dotnet"
  )
  if (( INCLUDE_DOTNETBROWSER )); then
    CACHE_PATHS+=("$HOME/Library/Application Support/DotNetBrowser")
  fi

  INSTALLER_DIRS=(
    "$HOME/Installers/microsoft/dotnet-installer"
  )

  PROFILE_FILES=(
    "$HOME/.zshrc"
    "$HOME/.zprofile"
    "$HOME/.zshenv"
    "$HOME/.zlogin"
    "$HOME/.bash_profile"
    "$HOME/.bashrc"
    "$HOME/.bash_login"
    "$HOME/.profile"
  )
}

collect_discovered_files() {
  CRASH_FILES=()
  PREF_FILES=()
  TEMP_FILES=()
  INSTALLER_FILES=()
  local f root d dr pr me
  local -a roots
  local -A seen

  me="$(id -un)"

  dr="$HOME/Library/Logs/DiagnosticReports"
  if [[ -d "$dr" ]]; then
    while IFS= read -r f; do
      [[ -n "$f" ]] && CRASH_FILES+=("$f")
    done < <(find "$dr" -maxdepth 1 -type f -name 'dotnet-*' 2>/dev/null)
    if [[ -d "$dr/Retired" ]]; then
      while IFS= read -r f; do
        [[ -n "$f" ]] && CRASH_FILES+=("$f")
      done < <(find "$dr/Retired" -maxdepth 1 -type f -name 'dotnet-*' 2>/dev/null)
    fi
  fi

  pr="$HOME/Library/Preferences"
  if [[ -d "$pr" ]]; then
    while IFS= read -r f; do
      [[ -n "$f" ]] && PREF_FILES+=("$f")
    done < <(find "$pr" -maxdepth 1 -mindepth 1 -name 'com.microsoft.dotnet*' 2>/dev/null)
  fi

  roots=()
  if [[ -n "${TMPDIR:-}" ]]; then
    roots+=("${TMPDIR%/}")
  fi
  roots+=(/tmp)
  for root in "${roots[@]}"; do
    [[ -d "$root" ]] || continue
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      if (( ! ${+seen["$f"]} )); then
        seen["$f"]=1
        TEMP_FILES+=("$f")
      fi
    done < <(find "$root" -maxdepth 1 -mindepth 1 -user "$me" \( -name 'dotnet-*' -o -name '.dotnet*' -o -name 'NuGetScratch*' -o -name 'MSBuildTemp*' \) 2>/dev/null)
  done

  for d in "$HOME/Downloads" "$HOME/Installers"; do
    [[ -d "$d" ]] || continue
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      if (( ! ${+seen["$f"]} )); then
        seen["$f"]=1
        INSTALLER_FILES+=("$f")
      fi
    done < <(find "$d" -maxdepth 3 -type f \( -name 'dotnet-sdk-*.pkg' -o -name 'dotnet-sdk-*.tar.gz' -o -name 'dotnet-install.sh' -o -name 'dotnet-core-uninstall*' -o -name 'dotnet-uninstall*' \) -not -path "$HOME/Installers/microsoft/dotnet-installer/*" 2>/dev/null)
  done
}

collect_projects() {
  PROJECT_TARGETS=()
  (( CLEAN_PROJECTS )) || return 0
  local dir="${PROJECTS_DIR:-$HOME/projects}"
  if [[ ! -d "$dir" ]]; then
    warn "Project folder not found: $dir"
    return 0
  fi
  if [[ "$dir" == "/" ]]; then
    warn "Refusing to scan / for project build folders."
    return 0
  fi
  local f
  while IFS= read -r f; do
    [[ -n "$f" ]] && PROJECT_TARGETS+=("$f")
  done < <(find "$dir" \( -name node_modules -o -name .git -o -name .claude -o -name '.dotnet-cleanup-backup-*' \) -prune -o -type d \( -name obj -o -name bin \) -prune -print 2>/dev/null)
}

collect_brew() {
  BREW_CASKS=()
  BREW_FORMULAS=()
  command -v brew >/dev/null 2>&1 || return 0
  local line
  while IFS= read -r line; do
    [[ "$line" == dotnet* ]] && BREW_CASKS+=("$line")
  done < <(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew list --cask 2>/dev/null)
  while IFS= read -r line; do
    [[ "$line" == dotnet* ]] && BREW_FORMULAS+=("$line")
  done < <(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew list --formula 2>/dev/null)
  return 0
}

collect_system() {
  RECEIPTS=()
  local id
  while IFS= read -r id; do
    [[ -n "$id" ]] && RECEIPTS+=("$id")
  done < <("$PKGUTIL" --pkgs 2>/dev/null | grep '^com\.microsoft\.dotnet\.')
  return 0
}

collect_profiles() {
  CHANGED_PROFILES=()
  local f out
  for f in "${PROFILE_FILES[@]}"; do
    [[ -f "$f" ]] || continue
    out=$(awk -v mode=removed "$PROFILE_AWK" "$f" 2>/dev/null) || continue
    if [[ -n "$out" ]]; then
      CHANGED_PROFILES+=("$f")
    fi
  done
  return 0
}

# ---------- path guards ----------

is_temp_item_path() {
  local p="$1" root base
  local -a roots
  roots=()
  if [[ -n "${TMPDIR:-}" ]]; then
    roots+=("${TMPDIR%/}")
  fi
  roots+=(/tmp)
  for root in "${roots[@]}"; do
    if [[ "$p" == "$root/"* ]]; then
      base="${p#$root/}"
      [[ "$base" == */* ]] && return 1
      case "$base" in
        dotnet-*|.dotnet*|NuGetScratch*|MSBuildTemp*) return 0 ;;
        *) return 1 ;;
      esac
    fi
  done
  return 1
}

is_system_path() {
  local p="$1" s
  for s in "${SYSTEM_ALLOWLIST[@]}"; do
    [[ "$p" == "$s" ]] && return 0
  done
  return 1
}

# A path is allowed only if it is under $HOME/, is an exact system allowlist
# path, or is a user-owned temp item with a dotnet temp name.
is_allowed_path() {
  local p="$1"
  if [[ "$p" == "$HOME/"* ]]; then
    return 0
  fi
  if is_system_path "$p"; then
    return 0
  fi
  if is_temp_item_path "$p"; then
    return 0
  fi
  return 1
}

# ---------- report ----------

print_items() {
  local title="$1" limit="$2"
  shift 2
  local -a items present
  items=("$@")
  present=()
  local p kb group_kb=0 count=0 shown=0
  for p in "${items[@]}"; do
    if [[ -e "$p" || -L "$p" ]]; then
      present+=("$p")
      kb=$(path_kb "$p")
      group_kb=$(( group_kb + kb ))
    fi
  done
  count=${#present[@]}
  if (( count == 0 )); then
    print -r -- "  $title: none"
    return 0
  fi
  print -r -- "  $title ($count item(s), $(human_kb "$group_kb")):"
  for p in "${present[@]}"; do
    if (( shown >= limit )); then
      print -r -- "    ... and $(( count - shown )) more"
      break
    fi
    kb=$(path_kb "$p")
    print -r -- "    - $(disp_path "$p")  [$(human_kb "$kb")]"
    shown=$(( shown + 1 ))
  done
  TOTAL_KB=$(( TOTAL_KB + group_kb ))
  TOTAL_COUNT=$(( TOTAL_COUNT + count ))
  return 0
}

print_plan() {
  TOTAL_KB=0
  TOTAL_COUNT=0
  local p b kb f out ln line
  print -r -- "dotnet removal plan for $USER (HOME=$HOME)"
  print -r -- ""
  print -r -- "User-level items:"
  print_items "SDK, runtime, and tool-manager paths" 25 "${DOTNET_PATHS[@]}"
  print_items "NuGet caches and config" 25 "${NUGET_PATHS[@]}"
  print_items "Other caches and data" 25 "${CACHE_PATHS[@]}"
  print_items "Installer folders" 25 "${INSTALLER_DIRS[@]}"
  print_items "Installer files in ~/Downloads and ~/Installers" 10 "${INSTALLER_FILES[@]}"
  print_items "Crash reports" 10 "${CRASH_FILES[@]}"
  print_items "Preference files" 10 "${PREF_FILES[@]}"
  print_items "Temp files" 10 "${TEMP_FILES[@]}"
  if (( CLEAN_PROJECTS )); then
    print_items "Project obj/ and bin/ folders under ${PROJECTS_DIR:-$HOME/projects}" 10 "${PROJECT_TARGETS[@]}"
  fi

  if (( ${#CHANGED_PROFILES[@]} == 0 )); then
    print -r -- "  Shell profile lines: none"
  else
    print -r -- "  Shell profile lines (${#CHANGED_PROFILES[@]} file(s)):"
    for f in "${CHANGED_PROFILES[@]}"; do
      out=$(awk -v mode=removed "$PROFILE_AWK" "$f" 2>/dev/null)
      print -r -- "    - $(disp_path "$f"):"
      while IFS= read -r ln; do
        [[ -n "$ln" ]] && print -r -- "        $ln"
      done <<< "$out"
    done
    TOTAL_COUNT=$(( TOTAL_COUNT + ${#CHANGED_PROFILES[@]} ))
  fi

  if (( ${#BREW_CASKS[@]} > 0 || ${#BREW_FORMULAS[@]} > 0 )); then
    print -r -- "  Homebrew packages:"
    for b in "${BREW_CASKS[@]}"; do
      print -r -- "    - cask: $b"
      TOTAL_COUNT=$(( TOTAL_COUNT + 1 ))
    done
    for b in "${BREW_FORMULAS[@]}"; do
      print -r -- "    - formula: $b"
      TOTAL_COUNT=$(( TOTAL_COUNT + 1 ))
    done
  fi

  print -r -- ""
  print -r -- "System-level items:"
  if (( USER_ONLY )); then
    print -r -- "  Skipped (--user-only is set)."
  else
    local sys_count=0
    for p in "${SYSTEM_ALLOWLIST[@]}"; do
      if [[ -e "$p" || -L "$p" ]]; then
        kb=$(path_kb "$p")
        print -r -- "    - $p  [$(human_kb "$kb")]"
        sys_count=$(( sys_count + 1 ))
        TOTAL_KB=$(( TOTAL_KB + kb ))
      fi
    done
    if (( ${#RECEIPTS[@]} > 0 )); then
      print -r -- "    - ${#RECEIPTS[@]} installer receipt(s) (com.microsoft.dotnet.*)"
      sys_count=$(( sys_count + ${#RECEIPTS[@]} ))
    fi
    if (( sys_count == 0 )); then
      print -r -- "  none"
    fi
    TOTAL_COUNT=$(( TOTAL_COUNT + sys_count ))
  fi

  if (( ${#RUNNING_PROCS[@]} > 0 )); then
    print -r -- ""
    print -r -- "WARNING: dotnet-related processes are running:"
    for line in "${RUNNING_PROCS[@]}"; do
      print -r -- "    $line"
    done
  fi

  print -r -- ""
  print -r -- "Total: $TOTAL_COUNT item(s), $(human_kb "$TOTAL_KB")"
}

# ---------- confirm / backup / log ----------

confirm() {
  (( ASSUME_YES )) && return 0
  local reply
  printf 'Proceed with removal? [y/N] '
  read -r reply || reply=""
  case "$reply" in
    y|Y|yes|YES|Yes) return 0 ;;
    *)
      print -r -- "Aborted. Nothing was changed."
      exit "$EXIT_ABORT"
      ;;
  esac
}

system_work_exists() {
  local p
  for p in "${SYSTEM_ALLOWLIST[@]}"; do
    if [[ -e "$p" || -L "$p" ]]; then
      return 0
    fi
  done
  (( ${#RECEIPTS[@]} > 0 )) && return 0
  return 1
}

prepare_backup() {
  local ts
  ts=$(date +%Y%m%d-%H%M%S)
  BACKUP_DIR="$HOME/.dotnet-cleanup-backup-$ts"
  if ! mkdir -p "$BACKUP_DIR/profiles"; then
    print -u2 -r -- "ERROR: cannot create backup folder: $BACKUP_DIR"
    exit "$EXIT_ERR"
  fi
  : > "$BACKUP_DIR/removed-items.txt" || exit "$EXIT_ERR"
  : > "$BACKUP_DIR/run.log" || exit "$EXIT_ERR"
  LOG_FILE="$BACKUP_DIR/run.log"
}

start_log() {
  exec > >(tee -a "$LOG_FILE") 2>&1
}

log_removed() {
  if [[ -n "${BACKUP_DIR:-}" ]]; then
    print -r -- "$1" >> "$BACKUP_DIR/removed-items.txt"
  fi
}

# ---------- removal ----------

remove_path() {
  local p="$1"
  if [[ ! -e "$p" && ! -L "$p" ]]; then
    return 0
  fi
  if ! is_allowed_path "$p"; then
    print -u2 -r -- "ERROR: refusing to remove path outside allowlist: $p"
    GUARD_FAILED=1
    return 1
  fi
  if (( DRY_RUN )); then
    return 0
  fi

  if is_system_path "$p"; then
    if (( USER_ONLY )); then
      return 0
    fi
    if ! sudo rm -rf "$p"; then
      print -u2 -r -- "ERROR: failed to remove: $p"
      REMOVE_FAILED=1
      return 1
    fi
  else
    if ! rm -rf "$p" 2>/dev/null; then
      print -u2 -r -- "ERROR: failed to remove: $p"
      REMOVE_FAILED=1
      return 1
    fi
  fi

  if [[ -e "$p" || -L "$p" ]]; then
    print -u2 -r -- "ERROR: path still exists after removal: $p"
    REMOVE_FAILED=1
    return 1
  fi
  REMOVED_COUNT=$(( REMOVED_COUNT + 1 ))
  log_removed "$p"
  return 0
}

remove_paths() {
  (( $# == 0 )) && return 0
  local p
  for p in "$@"; do
    remove_path "$p"
  done
  return 0
}

remove_user_items() {
  print -r -- "Removing user-level items ..."
  remove_paths "${DOTNET_PATHS[@]}"
  remove_paths "${NUGET_PATHS[@]}"
  remove_paths "${CACHE_PATHS[@]}"
  remove_paths "${INSTALLER_DIRS[@]}"
  remove_paths "${INSTALLER_FILES[@]}"
  remove_paths "${CRASH_FILES[@]}"
  remove_paths "${PREF_FILES[@]}"
  remove_paths "${TEMP_FILES[@]}"
  remove_paths "${PROJECT_TARGETS[@]}"
  print -r -- "User-level removal finished."
}

remove_brew_packages() {
  local name
  for name in "${BREW_CASKS[@]}"; do
    [[ "$name" == dotnet* ]] || continue
    print -r -- "Uninstalling Homebrew cask: $name"
    if ! HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew uninstall --cask "$name"; then
      warn "brew uninstall --cask $name failed"
      BREW_FAILED=1
    else
      REMOVED_COUNT=$(( REMOVED_COUNT + 1 ))
      log_removed "brew-cask:$name"
    fi
  done
  for name in "${BREW_FORMULAS[@]}"; do
    [[ "$name" == dotnet* ]] || continue
    print -r -- "Uninstalling Homebrew formula: $name"
    if ! HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 brew uninstall --formula "$name"; then
      warn "brew uninstall --formula $name failed"
      BREW_FAILED=1
    else
      REMOVED_COUNT=$(( REMOVED_COUNT + 1 ))
      log_removed "brew-formula:$name"
    fi
  done
  return 0
}

remove_system_items() {
  local p id
  local -a sys_existing
  sys_existing=()

  for p in "${SYSTEM_ALLOWLIST[@]}"; do
    if [[ -e "$p" || -L "$p" ]]; then
      sys_existing+=("$p")
    fi
  done

  for p in "${sys_existing[@]}"; do
    if ! is_system_path "$p"; then
      continue
    fi
    print -r -- "  sudo rm -rf $p"
    remove_path "$p"
  done

  for id in "${RECEIPTS[@]}"; do
    if [[ "$id" != com.microsoft.dotnet.* ]]; then
      continue
    fi
    print -r -- "  pkgutil --forget $id"
    if ! sudo "$PKGUTIL" --forget "$id" >/dev/null; then
      print -u2 -r -- "ERROR: pkgutil --forget failed for $id"
      REMOVE_FAILED=1
    else
      REMOVED_COUNT=$(( REMOVED_COUNT + 1 ))
      log_removed "receipt:$id"
    fi
  done
  return 0
}

# ---------- profile editing ----------

validate_profile() {
  local f="$1" base="${1:t}"
  case "$base" in
    .zsh*|*.zsh)   zsh -n "$f" ;;
    .bash*|*.bash) bash -n "$f" ;;
    *)             sh -n "$f" ;;
  esac
}

edit_profiles() {
  if (( ${#CHANGED_PROFILES[@]} == 0 )); then
    print -r -- "No shell profile changes needed."
    return 0
  fi
  print -r -- "Editing shell profile files ..."
  local f base backup tmp removed ln
  for f in "${CHANGED_PROFILES[@]}"; do
    [[ -f "$f" ]] || continue
    base="${f:t}"
    backup="$BACKUP_DIR/profiles/$base"
    if ! cp -p "$f" "$backup"; then
      print -u2 -r -- "ERROR: cannot back up $f"
      PROFILE_FAILED=1
      continue
    fi
    removed=$(awk -v mode=removed "$PROFILE_AWK" "$f" 2>/dev/null)
    if [[ -z "$removed" ]]; then
      continue
    fi
    tmp=$(mktemp "${TMPDIR:-/tmp}/dotnet-profile.XXXXXX") || {
      print -u2 -r -- "ERROR: mktemp failed"
      PROFILE_FAILED=1
      continue
    }
    if ! awk -v mode=keep "$PROFILE_AWK" "$f" > "$tmp" 2>/dev/null; then
      print -u2 -r -- "ERROR: failed to filter $f"
      rm -f "$tmp"
      PROFILE_FAILED=1
      continue
    fi
    if ! cat "$tmp" > "$f"; then
      print -u2 -r -- "ERROR: cannot write $f"
      rm -f "$tmp"
      PROFILE_FAILED=1
      continue
    fi
    rm -f "$tmp"
    print -r -- "  $(disp_path "$f"): removed"
    while IFS= read -r ln; do
      [[ -n "$ln" ]] && print -r -- "    - $ln"
    done <<< "$removed"
    if ! validate_profile "$f"; then
      print -u2 -r -- "ERROR: syntax check failed for $f. Restoring backup."
      cat "$backup" > "$f" 2>/dev/null
      PROFILE_FAILED=1
      continue
    fi
    print -r -- "    syntax check: OK"
    log_removed "profile-lines:$f"
  done
  return 0
}

# ---------- verification ----------

verify_all() {
  local failed=0 section p f found receipts_left
  print -r -- ""
  print -r -- "Verification:"

  section=0
  local -a static_check
  static_check=("${DOTNET_PATHS[@]}" "${NUGET_PATHS[@]}" "${CACHE_PATHS[@]}" "${INSTALLER_DIRS[@]}")
  for p in "${static_check[@]}"; do
    if [[ -e "$p" || -L "$p" ]]; then
      print -r -- "  FAIL: still exists: $(disp_path "$p")"
      section=1
    fi
  done
  if (( section )); then failed=1; else print -r -- "  OK: user paths are gone"; fi

  collect_discovered_files
  collect_projects
  section=0
  if (( ${#CRASH_FILES[@]} > 0 )); then
    print -r -- "  FAIL: ${#CRASH_FILES[@]} crash report(s) remain"
    section=1
  fi
  if (( ${#PREF_FILES[@]} > 0 )); then
    print -r -- "  FAIL: ${#PREF_FILES[@]} preference file(s) remain"
    section=1
  fi
  if (( ${#TEMP_FILES[@]} > 0 )); then
    print -r -- "  FAIL: ${#TEMP_FILES[@]} temp file(s) remain"
    section=1
  fi
  if (( ${#INSTALLER_FILES[@]} > 0 )); then
    print -r -- "  FAIL: ${#INSTALLER_FILES[@]} installer file(s) remain"
    section=1
  fi
  if (( ${#PROJECT_TARGETS[@]} > 0 )); then
    print -r -- "  FAIL: ${#PROJECT_TARGETS[@]} project build folder(s) remain"
    section=1
  fi
  if (( section )); then
    failed=1
  else
    print -r -- "  OK: crash reports, preferences, temp files, installer files, and project folders are gone"
  fi

  collect_profiles
  if (( ${#CHANGED_PROFILES[@]} > 0 )); then
    print -r -- "  FAIL: dotnet lines remain in:"
    for f in "${CHANGED_PROFILES[@]}"; do
      print -r -- "    $(disp_path "$f")"
    done
    failed=1
  else
    print -r -- "  OK: shell profiles have no dotnet lines"
  fi

  found=$(env -i HOME="$HOME" PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" /bin/zsh -c 'command -v dotnet' 2>/dev/null)
  if [[ -n "$found" ]]; then
    print -r -- "  FAIL: fresh shell still finds dotnet: $found"
    failed=1
  else
    print -r -- "  OK: fresh shell does not find dotnet"
  fi
  found=$(env -i HOME="$HOME" PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" /bin/zsh -c 'command -v dotnetup' 2>/dev/null)
  if [[ -n "$found" ]]; then
    print -r -- "  FAIL: fresh shell still finds dotnetup: $found"
    failed=1
  else
    print -r -- "  OK: fresh shell does not find dotnetup"
  fi

  if (( USER_ONLY )); then
    print -r -- "  SKIP: system-level checks (--user-only)"
  else
    section=0
    for p in "${SYSTEM_ALLOWLIST[@]}"; do
      if [[ -e "$p" || -L "$p" ]]; then
        print -r -- "  FAIL: still exists: $p"
        section=1
      fi
    done
    receipts_left=$("$PKGUTIL" --pkgs 2>/dev/null | grep -c '^com\.microsoft\.dotnet\.' || true)
    [[ -n "$receipts_left" ]] || receipts_left=0
    if [[ "$receipts_left" != "0" ]]; then
      print -r -- "  FAIL: $receipts_left installer receipt(s) remain"
      section=1
    fi
    if (( section )); then failed=1; else print -r -- "  OK: system paths and package receipts are gone"; fi
  fi

  collect_brew
  if (( ${#BREW_CASKS[@]} + ${#BREW_FORMULAS[@]} > 0 )); then
    print -r -- "  WARN: Homebrew still lists dotnet package(s)"
  else
    print -r -- "  OK: no Homebrew dotnet packages"
  fi

  if (( failed )); then
    print -r -- "  Verification: FAILED"
  else
    print -r -- "  Verification: PASSED"
  fi
  return "$failed"
}

print_summary() {
  print -r -- ""
  print -r -- "Summary:"
  print -r -- "  Removed: $REMOVED_COUNT item(s)"
  print -r -- "  Space: about $(human_kb "$TOTAL_KB")"
  if [[ -n "${BACKUP_DIR:-}" ]]; then
    print -r -- "  Backup folder: $BACKUP_DIR"
    print -r -- "  Removed list: $BACKUP_DIR/removed-items.txt"
  fi
  if (( USER_ONLY )) && system_work_exists; then
    print -r -- "  Note: system-level items remain because --user-only was set."
  fi
  if (( REMOVE_FAILED || PROFILE_FAILED || GUARD_FAILED )); then
    print -r -- "  Some steps failed. Check the errors above."
  fi
  if (( BREW_FAILED )); then
    print -r -- "  Some Homebrew uninstall steps failed. Check the warnings above."
  fi
  print -r -- "  Open a new terminal to clear old PATH and DOTNET_ROOT values."
  print -r -- "  Delete the backup folder when you are happy with the result."
}

# ---------- main ----------

main() {
  parse_args "$@"
  preflight

  collect_static_paths
  collect_discovered_files
  collect_projects
  collect_brew
  collect_system
  collect_profiles

  print_plan

  if (( DRY_RUN )); then
    print -r -- ""
    print -r -- "Dry run: no changes were made."
    return "$EXIT_OK"
  fi

  if (( ${#RUNNING_PROCS[@]} > 0 && ! FORCE )); then
    print -u2 -r -- ""
    print -u2 -r -- "ERROR: dotnet-related processes are running. Quit them first, or pass --force."
    exit "$EXIT_ABORT"
  fi

  if (( TOTAL_COUNT == 0 )); then
    print -r -- ""
    if (( USER_ONLY )) && system_work_exists; then
      print -r -- "No user-level items to remove. System-level items remain because --user-only is set."
    else
      print -r -- "Nothing to remove. This machine is already .NET free."
    fi
    return "$EXIT_OK"
  fi

  confirm

  # Ask for sudo before any deletion so a failed prompt leaves the machine untouched.
  if (( ! USER_ONLY )) && system_work_exists; then
    if [[ ! -t 0 ]]; then
      print -u2 -r -- "ERROR: sudo needs a terminal to read your password. Run this script in Terminal.app or iTerm2, or use --user-only."
      exit "$EXIT_ABORT"
    fi
    print -r -- "System-level changes need administrator rights. Enter your macOS password if asked."
    if ! sudo -v; then
      print -u2 -r -- "ERROR: sudo authentication failed. Nothing was removed."
      exit "$EXIT_ABORT"
    fi
  fi

  prepare_backup
  start_log

  print -r -- ""
  print -r -- "Starting removal ..."

  remove_user_items
  remove_brew_packages
  edit_profiles

  if (( USER_ONLY )); then
    print -r -- "Skipping system-level items (--user-only)."
  elif system_work_exists; then
    print -r -- "Removing system-level items ..."
    remove_system_items
  else
    print -r -- "No system-level items to remove."
  fi

  local verify_status=0
  verify_all || verify_status=1
  print_summary

  if (( verify_status || REMOVE_FAILED || PROFILE_FAILED || GUARD_FAILED )); then
    return "$EXIT_ERR"
  fi
  return "$EXIT_OK"
}

if [[ "${ZSH_EVAL_CONTEXT:-}" == "toplevel" ]]; then
  main "$@"
fi
