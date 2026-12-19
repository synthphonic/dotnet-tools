# dotnet-tools

Scripts and notes to remove .NET and Visual Studio for Mac from a Mac.

## Contents

| Folder | Status | Purpose |
|---|---|---|
| `dotnet-cleanup/` | Current | Remove .NET SDKs, runtimes, caches, config, and shell profile lines on macOS |
| `archive/vs-mac-1/` | Archived | Scripts to remove Visual Studio for Mac 2019 and related components |
| `archive/vs-mac-2/` | Archived | Scripts to remove Visual Studio for Mac 2022 and .NET |
| `archive/dotnet-core-uninstall/` | Archived | Microsoft `dotnet-core-uninstall` command line tool, version 1.4.251302 |

## Current tool: dotnet-cleanup

`dotnet-cleanup/uninstall-dotnet-macos.sh` removes all .NET items from a Mac:

- dotnetup SDKs, runtimes, and the dotnetup binary
- The system .NET root `/usr/local/share/dotnet` and its config files
- .NET installer package receipts
- NuGet, template, and crash report caches
- Installer leftovers in `~/Downloads` and `~/Installers`
- .NET lines in shell profiles such as `~/.zshrc`

Before it removes anything, it scans the machine and shows a plan with sizes. It asks for confirmation. It backs up any profile file it changes. After removal, it checks the result.

Full details are in [`dotnet-cleanup/PLAN.md`](dotnet-cleanup/PLAN.md).

### Usage

Run the script from Terminal.app or iTerm2:

```zsh
cd dotnet-cleanup
./uninstall-dotnet-macos.sh --dry-run    # preview. changes nothing
./uninstall-dotnet-macos.sh              # remove everything
```

The script calls `sudo` for the system paths. `sudo` needs a terminal for the password, so the Claude Code `!` prompt does not work for this step. Do not run the script with `sudo`.

### Main options

| Option | Effect |
|---|---|
| `--dry-run` | Show the plan with sizes. Change nothing |
| `--yes` | Skip the confirmation prompt |
| `--keep-nuget` | Keep `~/.nuget` and the NuGet caches |
| `--user-only` | Skip `sudo` and the system-level paths |
| `--include-dotnetbrowser` | Also remove the `DotNetBrowser` data folder |
| `--clean-projects [DIR]` | Also remove `obj/` and `bin/` folders under `DIR`. Default: `~/projects` |
| `--force` | Continue when dotnet processes are running |
| `--help` | Show all options |

### What it keeps by default

- Project source code
- `obj/` and `bin/` folders in projects
- Project-level NuGet folders such as `~/projects/.nuget`
- The `DotNetBrowser` data folder
- PowerShell, VS Code, and other apps
- Shell history files

## Archived tools

The `archive/` folder holds older tools for reference. They target older Visual Studio for Mac and .NET versions. They are not maintained.

### archive/vs-mac-1

Numbered scripts to remove Visual Studio for Mac 2019, Mono, Xamarin, Android SDKs, NuGet packages, and .NET package receipts. Run the scripts in number order from inside the folder. See `uninstall info.txt` in that folder.

Reference: [Uninstalling Visual Studio for Mac (2019)](https://docs.microsoft.com/en-us/visualstudio/mac/uninstall?view=vsmac-2019)

### archive/vs-mac-2

Scripts to remove Visual Studio for Mac 2022 and .NET. Run `uninstall-all.sh` from inside that folder:

```zsh
cd archive/vs-mac-2
./uninstall-all.sh
```

Some scripts in this folder do not have execute permission. Run them with `sh <script>` or run `chmod +x <script>` first.

Reference: [Uninstalling Visual Studio for Mac (2022)](https://docs.microsoft.com/en-us/visualstudio/mac/uninstall?view=vsmac-2022)

See also `archive/vs-mac-2/README.md`.

### archive/dotnet-core-uninstall

The Microsoft `dotnet-core-uninstall` command line tool, version 1.4.251302. It removes selected .NET SDK and runtime versions.

See `archive/dotnet-core-uninstall/readme.txt` for links.

## Repository layout

```
dotnet-tools/
├── README.md
├── dotnet-cleanup/
│   ├── PLAN.md
│   └── uninstall-dotnet-macos.sh
└── archive/
    ├── dotnet-core-uninstall/
    ├── vs-mac-1/
    └── vs-mac-2/
```
