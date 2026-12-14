# Fix ChilloutVR WASM builds on Linux

On Linux, the ChilloutVR CCK either fails to build WASM scripts or builds modules that crash as soon as the content spawns in game. This script fixes both problems for every project you build with the CCK.

## Symptoms

Any of these:

- **The build fails** with a linker crash:
  ```
  clang : error : unable to execute command: Segmentation fault (core dumped)
  clang : error : linker command failed due to signal
  ```
- **The build succeeds, but the content's scripts don't work in game.** For example, a prop spawns but nothing on it reacts. ChilloutVR's `Player.log` shows the module trapping with `unreachable` in `InitializeGlobalTablesForModule` while starting up.
- **A NuGet warning during the build:**
  ```
  warning NU1603: WasmModule depends on runtime.linux-x64.Microsoft.DotNet.ILCompiler.LLVM (>= 9.0.0-preview.7.24406.1) but ...
  ```

## Quick start

1. **In Unity, build or upload something that uses a WASM script once.** It will probably fail. That's fine: the CCK installs its build tools on the first try, and the script needs them.
2. **Run the script:**
   ```bash
   chmod +x fix-cvr-wasm-linux.sh
   ./fix-cvr-wasm-linux.sh
   ```
3. **Build or upload again in Unity** as normal.

The first run downloads about 64 MB and takes under a minute.

## Requirements

- x86_64 Linux (the CCK's build tools are x64 only)
- `wine`, `curl` and `unzip`

If one is missing, the script tells you how to install it:

| Distro | Command |
|---|---|
| Arch | `sudo pacman -S wine curl unzip` |
| Debian / Ubuntu | `sudo apt install wine64 curl unzip` |
| Fedora | `sudo dnf install wine curl unzip` |

## Options

| Command | What it does |
|---|---|
| `./fix-cvr-wasm-linux.sh` | Installs the fix, or repairs it. Safe to run again: nothing is downloaded twice. |
| `./fix-cvr-wasm-linux.sh --check` | Reports whether the fix is installed. Exits with 1 if it isn't. |
| `./fix-cvr-wasm-linux.sh --uninstall` | Removes the fix from the CCK's build settings and keeps the downloaded compiler. |

## Re-run after CCK updates

When the CCK updates its WASM module, it replaces the build-settings file the fix hooks into, so the fix disappears. If WASM builds break again after a CCK update, run the script again. `--check` tells you whether that's needed.

## What's wrong, and what the script changes

### 1. The wrong compiler version

The CCK compiles C# to WASM with `ILCompiler.LLVM 9.0.0-preview.7.24406.1`, but Microsoft never published a Linux build of that exact version. NuGet silently uses a newer one (`rc.1`) for the compiler while the WASM runtime stays on `preview.7`. The build reports success, but the mismatched module crashes on startup in game.

**Fix:** download the Windows build of the exact version the CCK asks for and run it through Wine. The script:
- reads the version from the CCK's own settings, so it follows the CCK if the pinned version changes
- downloads it from Microsoft's package feed and checks the download against a known checksum
- runs the compiler in its own Wine prefix (separate from your normal Wine setup) and checks that it starts

### 2. A linker crash

`wasm-ld` crashes while compressing relocations in Release builds.

**Fix:** skip that step and strip the module instead. The module is a little larger, and its behaviour is the same. To keep function names in the module for debugging, build with `-p:CVRKeepSymbols=true`.

### Where the files go

Everything goes in the CCK's tools folder, `~/.local/share/ChilloutVR/CVRBuildTools/` (or `$XDG_DATA_HOME/ChilloutVR/CVRBuildTools/` if you set `XDG_DATA_HOME`):

| Path | Contents |
|---|---|
| `ilc-win-x64-<version>/tools/` | The Windows compiler plus a small `ilc` wrapper script that starts it with Wine |
| `ilc-win-x64-<version>/wineprefix/` | The compiler's own Wine prefix |
| `linux-wasm-fix/CVRLinuxWasmFix.targets` | Both fixes, as MSBuild settings |
| `CCKWasmModule/WasmModule.props` | Gets one extra line that imports the fix (marked `CVR-LINUX-WASM-FIX`). A copy of the original is saved next to it as `WasmModule.props.orig`. |

The import only applies on Linux. Nothing in your Unity project is changed.

## Not covered: Unity project package errors

If uploads fail earlier, while Unity compiles your project's own scripts, that's a different problem. One cause is a project created from a VRChat template, such as an ALCOM template, that still contains the VRChat SDK packages. Remove or disable those packages and add `com.unity.postprocessing` if the CCK asks for it.

## Testing

The script was tested on Arch Linux with Wine 11 and CCK WASM module 0.0.86:
- **Fresh setup:** with only the CCK's own tools installed, it downloaded and set everything up.
- **Same result as a working build:** a project laid out like the ones the CCK generates then produced a module byte-for-byte identical to a build already confirmed working in game.
- **Without the fix:** the same build crashed in the linker.
