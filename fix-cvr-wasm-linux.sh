#!/usr/bin/env bash
# fix-cvr-wasm-linux.sh: make ChilloutVR CCK WASM builds work on Linux.
#
# Two problems break WASM modules built by the CCK on Linux:
#
#  1. Wrong compiler. The CCK pins ILCompiler.LLVM 9.0.0-preview.7.24406.1, but no Linux build of that
#     version was ever published. NuGet quietly substitutes a newer compiler (rc.1) while the WASM runtime
#     stays preview.7. The build "succeeds", but the module traps ("unreachable" in
#     InitializeGlobalTablesForModule) as soon as the content spawns in game.
#     Fix: download the Windows build of the exact pinned compiler and run it under Wine.
#
#  2. Linker crash. wasm-ld segfaults while compressing relocations in Release builds.
#     Fix: turn that step off and strip the module instead.
#
# The fixes live in their own file inside CVRBuildTools. One import line is added to the CCK's shared
# WasmModule.props, so every project the CCK builds picks them up (including projects that already
# import that file). Windows and macOS builds are not affected.
#
# Usage:
#   ./fix-cvr-wasm-linux.sh             install or repair
#   ./fix-cvr-wasm-linux.sh --check     only report whether the fix is installed
#   ./fix-cvr-wasm-linux.sh --uninstall remove the import line (keeps the downloaded compiler)
#   add --tools-dir DIR to any of these if your CVRBuildTools folder is somewhere unusual
#
# Run it after building WASM in Unity at least once (the CCK installs its build tools then). Run it again
# whenever the CCK updates its WASM module: the update replaces WasmModule.props.
# Needs: x86_64 Linux, wine, curl, unzip.

set -euo pipefail

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ✓\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  !\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

MODE=install
TOOLS_ARG=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) MODE=check ;;
        --uninstall) MODE=uninstall ;;
        --tools-dir) [[ $# -ge 2 ]] || die "--tools-dir needs a folder"; TOOLS_ARG="$2"; shift ;;
        --tools-dir=*) TOOLS_ARG="${1#*=}" ;;
        -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
    shift
done

MARKER="CVR-LINUX-WASM-FIX"
# Known-good download (sha256) for the version the CCK pins at the time of writing.
KNOWN_VERSION="9.0.0-preview.7.24406.1"
KNOWN_SHA256="d3bd49331d4349e1eec1fb601aec5b339aebdd2c20f0a8956ebc006213eb13f3"

[[ "$(uname -s)" == Linux ]] || die "this fix is only for Linux."

# ── find the CCK's tools folder ──────────────────────────────────────────────────────────────────────
# The CCK uses Environment.SpecialFolder.LocalApplicationData, which is $XDG_DATA_HOME or ~/.local/share.
# A Flatpak or Snap Unity Hub gives Unity its own data folder, so look there too.
CANDIDATES=()
if [[ -n "$TOOLS_ARG" ]]; then
    CANDIDATES=("${TOOLS_ARG%/}")
else
    [[ -n "${XDG_DATA_HOME:-}" ]] && CANDIDATES+=("$XDG_DATA_HOME/ChilloutVR/CVRBuildTools")
    CANDIDATES+=("$HOME/.local/share/ChilloutVR/CVRBuildTools")
    for d in "$HOME"/.var/app/*/data/ChilloutVR/CVRBuildTools "$HOME"/snap/*/current/.local/share/ChilloutVR/CVRBuildTools; do
        [[ -d "$d" ]] && CANDIDATES+=("$d")
    done
fi

TOOLS_DIRS=()    # tools folders that exist
MODULE_DIRS=()   # tools folders that have a CCK WASM module (normal or "-dev")
for d in "${CANDIDATES[@]}"; do
    [[ -d "$d" ]] || continue
    [[ " ${TOOLS_DIRS[*]-} " == *" $d "* ]] && continue
    TOOLS_DIRS+=("$d")
    if [[ -f "$d/CCKWasmModule/WasmModule.props" || -f "$d/CCKWasmModule-dev/WasmModule.props" ]]; then
        MODULE_DIRS+=("$d")
    fi
done

# Explain why the module isn't there. The CCK installs .NET, then the WASI SDK, then the WASM module, and
# (since CCK 4.0.3) stops at the first step that fails, so the first missing piece is the one that broke.
explain_missing() {
    if [[ ${#TOOLS_DIRS[@]} -eq 0 ]]; then
        warn "couldn't find the CCK's build tools. Looked in:"
        for d in "${CANDIDATES[@]}"; do echo "      $d" >&2; done
        cat >&2 <<EOF
   Unity hasn't tried to compile WASM yet, or keeps its data somewhere else.
   - Build or upload content that has a WASM script on it once. While it builds you should see
     "Installing .NET SDK" / "Compiling Wasm" progress bars, and the Unity console says what went wrong.
   - If you know where the folder is, run:  $0 --tools-dir /path/to/ChilloutVR/CVRBuildTools
EOF
        return
    fi
    for d in "${TOOLS_DIRS[@]}"; do
        warn "found $d, but the CCK's WASM module isn't in it."
        if [[ ! -x "$d/local-dotnet/dotnet" ]]; then
            echo "   The .NET SDK install failed, so the CCK stopped before downloading the rest." >&2
            echo "   Look for \"Failed to install .NET SDK\" in the Unity console. Its installer needs curl or wget." >&2
        elif [[ ! -f "$d/wasi-sdk/.version" ]]; then
            echo "   The WASI SDK download failed, so the CCK stopped before downloading the WASM module." >&2
            echo "   Look for \"Failed to install WASI SDK\" in the Unity console (it downloads from github.com and needs tar)." >&2
        else
            echo "   The WASM module download failed. Look for \"Failed to install latest CCK Wasm Module\" in the" >&2
            echo "   Unity console. If you turned on the CCK's \"dev WASM module\" option, turn it off." >&2
        fi
    done
    echo "   Fix that, build once more in Unity, then run this script again." >&2
}

if [[ $MODE == check ]]; then
    [[ ${#MODULE_DIRS[@]} -gt 0 ]] || { explain_missing; exit 1; }
    status=0
    for TOOLS in "${MODULE_DIRS[@]}"; do
        for p in "$TOOLS/CCKWasmModule/WasmModule.props" "$TOOLS/CCKWasmModule-dev/WasmModule.props"; do
            [[ -f "$p" ]] || continue
            if grep -q "$MARKER" "$p"; then ok "fix imported by $p"; else warn "fix NOT imported by $p"; status=1; fi
        done
        f="$TOOLS/linux-wasm-fix/CVRLinuxWasmFix.targets"
        if [[ -f "$f" ]]; then ok "fix file present: $f"; else warn "fix file missing: $f"; status=1; fi
    done
    exit $status
fi

if [[ $MODE == uninstall ]]; then
    for TOOLS in "${MODULE_DIRS[@]}"; do
        for p in "$TOOLS/CCKWasmModule/WasmModule.props" "$TOOLS/CCKWasmModule-dev/WasmModule.props"; do
            if [[ -f "$p" ]] && grep -q "$MARKER" "$p"; then
                sed -i "/$MARKER/d" "$p"
                ok "removed the import from $p"
            fi
        done
    done
    ok "done (any downloaded compiler is left in place)"
    exit 0
fi

# ── install ──────────────────────────────────────────────────────────────────────────────────────────

[[ ${#MODULE_DIRS[@]} -gt 0 ]] || { explain_missing; exit 1; }

say "Checking requirements"
[[ "$(uname -m)" == x86_64 ]] || die "x86_64 is required (the CCK's build tools are x64 only)."
for cmd in wine curl unzip; do
    command -v "$cmd" >/dev/null || die "'$cmd' is not installed. Install it with your package manager, e.g.
    Arch:          sudo pacman -S wine curl unzip
    Debian/Ubuntu: sudo apt install wine64 curl unzip
    Fedora:        sudo dnf install wine curl unzip"
done
ok "wine $(wine --version 2>/dev/null | sed 's/^wine-//'), curl, unzip"

install_into() {
TOOLS="$1"
FIX_DIR="$TOOLS/linux-wasm-fix"
FIX_FILE="$FIX_DIR/CVRLinuxWasmFix.targets"
PROPS_FILES=()
for d in "$TOOLS/CCKWasmModule" "$TOOLS/CCKWasmModule-dev"; do
    [[ -f "$d/WasmModule.props" ]] && PROPS_FILES+=("$d/WasmModule.props")
done
say "CCK build tools: $TOOLS"
case "$TOOLS" in
    "$HOME"/.var/app/*) warn "this is a Flatpak Unity Hub. The compiler runs Wine through flatpak-spawn, which needs
      the Hub to be allowed to talk to org.freedesktop.Flatpak (untested setup)." ;;
esac

# The compiler version the CCK asks for (read from its props, so a future CCK pin is followed).
VERSION="$(grep -o 'Microsoft.DotNet.ILCompiler.LLVM" Version="[^"]*"' "${PROPS_FILES[0]}" | head -1 | sed 's/.*Version="//; s/"$//')"
[[ -n "$VERSION" ]] || die "couldn't find the ILCompiler.LLVM version in ${PROPS_FILES[0]}"
ok "CCK pins ILCompiler.LLVM $VERSION"

ILC_DIR="$TOOLS/ilc-win-x64-$VERSION"
ILC_TOOLS="$ILC_DIR/tools"

if [[ -f "$ILC_TOOLS/ilc.exe" ]]; then
    say "Windows compiler $VERSION already downloaded"
else
    say "Downloading the Windows build of the compiler ($VERSION, ~64 MB)"
    PKG="runtime.win-x64.microsoft.dotnet.ilcompiler.llvm"
    TMP="$(mktemp -d)"
    trap 'rm -rf "${TMP:-}"' EXIT
    URLS=(
        "https://pkgs.dev.azure.com/dnceng/public/_packaging/dotnet-experimental/nuget/v3/flat2/$PKG/$VERSION/$PKG.$VERSION.nupkg"
        "https://api.nuget.org/v3-flatcontainer/$PKG/$VERSION/$PKG.$VERSION.nupkg"
    )
    got=""
    for url in "${URLS[@]}"; do
        if curl -fL --retry 3 --progress-bar -o "$TMP/ilc.nupkg" "$url"; then got=1; break; fi
    done
    [[ -n "$got" ]] || die "couldn't download $PKG $VERSION from the dotnet-experimental feed or nuget.org."

    if [[ "$VERSION" == "$KNOWN_VERSION" ]]; then
        echo "$KNOWN_SHA256  $TMP/ilc.nupkg" | sha256sum -c --quiet - || die "the download doesn't match the expected checksum."
        ok "checksum matches"
    else
        warn "the CCK now pins $VERSION, which this script hasn't been tested with (no checksum to compare)."
    fi

    unzip -q "$TMP/ilc.nupkg" 'tools/*' -d "$TMP/pkg"
    mkdir -p "$ILC_DIR"
    rm -rf "$ILC_TOOLS"
    mv "$TMP/pkg/tools" "$ILC_TOOLS"
    ok "unpacked to $ILC_TOOLS"
fi

# MSBuild runs "$(IlcToolsPath)ilc" on Linux, so this wrapper starts ilc.exe under Wine in its own prefix.
cat > "$ILC_TOOLS/ilc" <<'EOF'
#!/usr/bin/env bash
# Runs the Windows build of ILCompiler.LLVM under Wine (written by fix-cvr-wasm-linux.sh).
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export WINEPREFIX="$DIR/../wineprefix"
export WINEDEBUG=-all
export WINEDLLOVERRIDES="mscoree,mshtml="
# Inside a Flatpak (e.g. Flatpak Unity Hub) Wine usually isn't available, so ask the host to run it.
if ! command -v wine >/dev/null 2>&1 && [ -f /.flatpak-info ] && command -v flatpak-spawn >/dev/null 2>&1; then
    exec flatpak-spawn --host --directory="$PWD" env WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
        WINEDLLOVERRIDES="$WINEDLLOVERRIDES" wine "$DIR/ilc.exe" "$@"
fi
exec wine "$DIR/ilc.exe" "$@"
EOF
chmod +x "$ILC_TOOLS/ilc"

say "Setting up the Wine prefix and testing the compiler"
export WINEPREFIX="$ILC_DIR/wineprefix" WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml="
if [[ ! -f "$WINEPREFIX/system.reg" ]]; then
    wineboot -i >/dev/null 2>&1 || true
fi
ILC_OUT="$("$ILC_TOOLS/ilc" --version 2>/dev/null | tr -d '\r' | grep -E '^[0-9]' | head -1 || true)"
[[ "$ILC_OUT" == "$VERSION"* ]] || die "the compiler didn't run under Wine (got: '${ILC_OUT:-nothing}').
Try: WINEPREFIX=\"$WINEPREFIX\" wine \"$ILC_TOOLS/ilc.exe\" --version"
ok "ilc.exe runs under Wine: $ILC_OUT"
unset WINEPREFIX WINEDEBUG WINEDLLOVERRIDES

say "Writing the MSBuild fix"
mkdir -p "$FIX_DIR"
cat > "$FIX_FILE" <<EOF
<Project>
  <!-- Written by fix-cvr-wasm-linux.sh. Imported by the CCK's WasmModule.props on Linux. -->

  <!-- 1. Use the exact compiler version the CCK pins (Windows build under Wine): NuGet's Linux substitute
          builds modules that trap on startup in ChilloutVR. -->
  <PropertyGroup>
    <CVRWineIlcPath>$ILC_TOOLS/</CVRWineIlcPath>
  </PropertyGroup>
  <PropertyGroup Condition="Exists('\$(CVRWineIlcPath)ilc')">
    <IlcToolsPath>\$(CVRWineIlcPath)</IlcToolsPath>
  </PropertyGroup>

  <!-- 2. wasm-ld segfaults compressing relocations. The flag is only added when NativeDebugSymbols isn't
          true, so set it right before linking (after compiling, so no debug info is generated) and
          strip the module instead. Build with -p:CVRKeepSymbols=true to keep function names. -->
  <Target Name="CVRDisableCompressRelocations" BeforeTargets="LinkNativeLlvm">
    <PropertyGroup><NativeDebugSymbols>true</NativeDebugSymbols></PropertyGroup>
    <ItemGroup Condition="'\$(CVRKeepSymbols)' != 'true'"><LinkerArg Include="-Wl,--strip-all" /></ItemGroup>
  </Target>
</Project>
EOF
ok "$FIX_FILE"

say "Hooking it into the CCK"
IMPORT_LINE="    <Import Project=\"$FIX_FILE\" Condition=\"'\$([MSBuild]::IsOSPlatform(&quot;Linux&quot;))' == 'true' and Exists('$FIX_FILE')\" /> <!-- $MARKER -->"
for p in "${PROPS_FILES[@]}"; do
    if grep -q "$MARKER" "$p"; then
        sed -i "/$MARKER/d" "$p"      # replace an older line (paths may have changed)
    fi
    [[ -f "$p.orig" ]] || cp "$p" "$p.orig"
    # Insert the import on its own line just before the last </Project>. (ENVIRON, not -v, so awk doesn't
    # interpret the backslash-free but quote-heavy line.)
    IMPORT_LINE="$IMPORT_LINE" awk '
        { lines[NR] = $0 }
        END {
            last = 0
            for (i = 1; i <= NR; i++) if (index(lines[i], "</Project>")) last = i
            for (i = 1; i <= NR; i++) {
                if (i == last) {
                    pos = index(lines[i], "</Project>")
                    if (pos > 1) { print substr(lines[i], 1, pos - 1); lines[i] = substr(lines[i], pos) }
                    print ENVIRON["IMPORT_LINE"]
                }
                print lines[i]
            }
        }' "$p" > "$p.tmp" && mv "$p.tmp" "$p"
    grep -q "$MARKER" "$p" || die "couldn't add the import to $p"
    ok "$p (original saved as $(basename "$p").orig)"
done
}

for t in "${MODULE_DIRS[@]}"; do install_into "$t"; done

echo
ok "Done. Build/upload your content in Unity as usual; WASM modules should now start in game."
echo "   Re-run this script if the CCK updates its WASM module (check with: $0 --check)."
