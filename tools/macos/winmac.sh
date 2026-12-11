#!/bin/sh
# Builds WinMac for Windows and runs it on macOS under CrossOver Wine with
# Apple's D3DMetal. Arguments go to winmac.exe, for example:
#   tools/macos/winmac.sh config
#   tools/macos/winmac.sh run --execute <path to the game's executable>
# WINE defaults to the Wine that tools/macos/build-crossover-wine.sh builds:
# this checkout's own (target/wine-cx), else the one behind the space-free
# link in ~/Library/Caches/winmac-macos. Every checkout's setup points that
# link at its own target/, so it names whichever ran setup last; only the
# build needs it.
# WINMAC_DIAGNOSTICS=1 builds with the diagnostics feature (debug logs,
# black-frame reports, frame capture and the other debugging switches).
# WINMAC_PREBUILT_SHA256 uses the exact installed PE under target/, with no build.
# Only the dedicated ordinary Beta role or guarded A/B lanes may use pinned alternate PEs.
set -e
# Resolve a caller-supplied relative path before entering the checkout.
case "${WINE:-}" in
    ''|/*) ;;
    *) WINE="$PWD/$WINE" ;;
esac
cd "$(dirname "$0")/../.."
ROOT="$PWD"
TARGET=x86_64-pc-windows-gnullvm
prebuilt="${WINMAC_PREBUILT_SHA256:-}"
prebuilt_default="$ROOT/target/$TARGET/release/winmac.exe"
prebuilt_exe="${WINMAC_PREBUILT_EXE:-$prebuilt_default}"
bridge_so="${WINMAC_PREBUILT_BRIDGE_SO_SHA256:-}"
bridge_dll="${WINMAC_PREBUILT_BRIDGE_DLL_SHA256:-}"
prebuilt_role=baseline
direct_fg="${WINMAC_FG_DIRECT_GENERATED:-}"
direct_stage=metal-beta-direct-generated-compile-93a90407
wave_arm="${WINMAC_LARP_WAVE_PAIR_ARM:-}"
wave_stage=metal-beta-larp-wave-pair-v1
shadow_stage=metal-beta-shadow922e-ab-v1
d16_stage=metal-beta-d16-clear-ab-v1
x2_pacing_stage=metal-beta-x2-pacing-ab-v1
{ [ "$wave_arm" != K ] && [ "$wave_arm" != D ] && [ "$wave_arm" != Y ] && [ "$wave_arm" != N ] && [ "$wave_arm" != G ]; } || wave_stage="$shadow_stage"
[ "$wave_arm" != E ] || wave_stage="$d16_stage"
[ "$wave_arm" != F ] || wave_stage="$x2_pacing_stage"
if [ "$wave_arm" != F ] && [ -n "${WINMAC_FG_X2_PACE_EXPERIMENT+x}" ]; then
    echo 'winmac.sh: X2 pacing requires the exact sealed diagnostic lane.' >&2; exit 69
fi
if [ "$wave_arm" != E ] && [ -n "${WINMAC_METAL_D16_CLEAR_ELIDE+x}" ]; then
    echo 'winmac.sh: D16 clear elision requires the exact sealed diagnostic lane.' >&2; exit 69
fi
if [ "$wave_arm" != D ] && [ -n "${WINMAC_METAL_RT_DECODE_SCOPE+x}" ]; then
    echo 'winmac.sh: RT decode scope requires the exact sealed diagnostics lane.' >&2; exit 69
fi
if [ "$wave_arm" != K ] &&
   [ -n "${WINMAC_BETA_922E_WAVEPACK+x}${WINMAC_BETA_922E_WAVEPACK_DXIL+x}${WINMAC_BETA_922E_SEALED_ARM+x}" ]; then
    echo 'winmac.sh: 922e flags require the exact sealed diagnostics lane.' >&2; exit 69
fi
if [ -n "$wave_arm${WINMAC_LARP_WAVE_PAIR_DIR:-}" ] ||
   [ "${BRIDGE_DIR:-}" = "$wave_stage" ] || [ "${BRIDGE_DIR:-}" = "$shadow_stage" ] ||
   [ "${BRIDGE_DIR:-}" = "$d16_stage" ] || [ "${BRIDGE_DIR:-}" = "$x2_pacing_stage" ]; then
    case "$wave_arm" in
        A|B|S) wave_pe="$ROOT/Beta/.larp-wave-pair-v1/winmac.exe" ;;
        R|P) wave_pe="$ROOT/Beta/.resolve34-ab-v1/winmac.exe" ;;
        K|D|Y|N|E|F|G) wave_pe="$ROOT/Beta/.shadow922e-ab-v1/winmac.exe" ;;
        *) echo 'winmac.sh: invalid sealed diagnostic arm.' >&2; exit 69 ;;
    esac
    [ "${BRIDGE_DIR:-}" = "$wave_stage" ] && [ "${WINMAC_PERF_AB:-0}" = 1 ] &&
    [ "${WINMAC_PREBUILT_EXE:-}" = "$wave_pe" ] &&
    [ -n "$prebuilt" ] && [ -n "$bridge_so" ] && [ -n "$bridge_dll" ] &&
    [ -z "$direct_fg" ] || {
        echo 'winmac.sh: wave-pair requires the sealed diagnostic runtime plus exact pins.' >&2; exit 69
    }
    prebuilt_role=wave-pair-v1
    { [ "$wave_arm" != R ] && [ "$wave_arm" != P ]; } || prebuilt_role=resolve34-ab-v1
    { [ "$wave_arm" != K ] && [ "$wave_arm" != D ] && [ "$wave_arm" != Y ] && [ "$wave_arm" != N ] && [ "$wave_arm" != G ]; } || prebuilt_role=shadow922e-ab-v1
    { [ "$wave_arm" != E ] && [ "$wave_arm" != F ]; } || prebuilt_role=shadow922e-ab-v1
fi
if [ "${BRIDGE_DIR:-}" = "$direct_stage" ] || [ -n "$direct_fg" ]; then
    case "$direct_fg" in
        0|1) ;;
        *) echo 'winmac.sh: invalid direct-generated A/B arm.' >&2; exit 69 ;;
    esac
    [ "${BRIDGE_DIR:-}" = "$direct_stage" ] && [ "${WINMAC_PERF_AB:-0}" = 1 ] &&
    [ -z "${WINMAC_PREBUILT_EXE:-}" ] &&
    [ "$prebuilt" = 2e86ba9c9e478fe4af4bc99dfea65a0160dfeb3e4db7f3c51781e111f21764c1 ] &&
    [ "$bridge_so" = e6fec46fe968215c34f60057394ad870d7fe95711068a576e76c282244cb0fc1 ] &&
    [ "$bridge_dll" = b5a8ceb57feaa8a6b9656fdef1ccd3a285bcfc13f47c49d1edf39fe435e3a7e2 ] &&
    [ "${WINMAC_FG_DRAIN_PHASES:-}" = 1 ] &&
    [ "${WINMAC_OUTPUT:-}" = 1920x1080 ] && [ "${WINMAC_METAL_RETINA:-}" = 1 ] &&
    [ "${WINMAC_METAL_DISPLAY_SYNC:-}" = 0 ] && [ "${WINMAC_FIDELITYFX_NATIVE:-}" = 1 ] &&
    [ "${WINMAC_FIDELITYFX_METALFX:-}" = temporal ] &&
    [ "${WINMAC_FG_X2_LATE_DROP:-}" = 0 ] && [ "${WINMAC_METALFX_RGB9E5_FAST:-}" = 0 ] &&
    [ "${WINMAC_FG_PACING:-}" = '' ] && [ "${WINMAC_METAL_RT_POSITIONS_MB:-}" = 256 ] || {
        echo 'winmac.sh: direct-generated A/B settings or artifact pins do not match.' >&2; exit 69
    }
fi
if [ "${WINMAC_PERF_AB:-0}" = 1 ] &&
   { [ -z "$prebuilt" ] || [ -z "$bridge_so" ] || [ -z "$bridge_dll" ]; }; then
    echo 'winmac.sh: A/B requires an exact PE and both bridge hashes.' >&2
    exit 2
fi
if [ -n "${WINMAC_PREBUILT_ORDINARY_CACHE+x}" ]; then
    stage="$ROOT/Beta/.ordinary-buffer-cache-v1"
    [ "$WINMAC_PREBUILT_ORDINARY_CACHE" = 1 ] &&
    [ "${WINMAC_PREBUILT_EXE:-}" = "$stage/winmac.exe" ] &&
    [ "$prebuilt" = 77f0a478d81d27ab85b544f01f64a0de39555cb3a9a7ee18a8c5287dc54c2b9e ] &&
    [ "$bridge_so" = eaee4439235d8728b1271e34f93eb884c79f3e2a185c644493e3f2bd1a5080af ] &&
    [ "$bridge_dll" = fbcde25bd98a4313571c2c5272255e3c8c09471fa7f8b9407960562425ab5ff5 ] &&
    [ "${BRIDGE_DIR:-}" = metal-beta-adaptive ] &&
    [ "${WINMAC_GPU:-}" = metal ] &&
    [ "${WINMAC_METAL_BUFFER_CACHE:-}" = 1 ] &&
    [ "${WINMAC_METAL_VIEW_CACHE:-}" = 1 ] &&
    [ "${WINMAC_VIEW_INLINE:-}" = all ] &&
    [ "${WINMAC_PERF_AB:-0}" = 0 ] &&
    [ "${WINMAC_DIAGNOSTICS:-0}" = 0 ] &&
    [ "${WINMAC_METAL_SESSION_WATCH:-0}" = 0 ] &&
    [ -z "$wave_arm$direct_fg" ] &&
    { [ -z "${WINEMSYNC+x}" ] || { [ "$WINEMSYNC" = 1 ] && [ "${WINMAC_CONSOLE:-}" = series-x ]; }; } &&
    { [ "${WINMAC_CONSOLE:-}" = series-s ] || [ "${WINMAC_CONSOLE:-}" = series-x ]; } &&
    [ -d "$stage" ] && [ ! -L "$stage" ] && [ -O "$stage" ] &&
    [ "$(/usr/bin/stat -f %Lp "$stage")" = 700 ] &&
    [ -f "$prebuilt_exe" ] && [ ! -L "$prebuilt_exe" ] && [ -O "$prebuilt_exe" ] &&
    [ -r "$prebuilt_exe" ] && [ "$(/usr/bin/stat -f %Lp "$prebuilt_exe")" = 400 ] || {
        echo 'winmac.sh: ordinary Beta buffer cache requires exact runtime pins and clean non-diagnostic settings.' >&2
        exit 69
    }
    prebuilt_role=ordinary-buffer-cache-v1
elif [ -n "${WINMAC_PREBUILT_EXE:-}" ] && [ -z "$wave_arm" ]; then
    candidate="$ROOT/Beta/.performance-candidate"
    [ -n "$prebuilt" ] && [ "$prebuilt_exe" = "$candidate/winmac.exe" ] &&
    [ -d "$candidate" ] && [ ! -L "$candidate" ] && [ -O "$candidate" ] &&
    [ -f "$prebuilt_exe" ] && [ ! -L "$prebuilt_exe" ] && [ -O "$prebuilt_exe" ] &&
    [ -n "$bridge_so" ] && [ -n "$bridge_dll" ] &&
    [ "${WINMAC_PERF_AB:-}" = 1 ] &&
    [ "${WINMAC_CONSOLE:-}" = series-x ] && [ "${WINMAC_SHADER_REPLACE:-}" = off ] &&
    [ "${WINMAC_SHADER_REPLACE_DIR:-}" = "Z:$(printf '%s' "$ROOT/target/shader-replace" | /usr/bin/tr '/' '\\')" ] &&
    [ "${WINMAC_ASYNC_PRESENT:-}" = 1 ] && [ "${WINMAC_METALFX_FG:-}" = 1 ] &&
    [ "${WINMAC_FG_ADAPTIVE60:-}" = 0 ] && [ "${RAYS:-}" = 1 ] || {
        echo 'winmac.sh: candidate needs the fixed staged PE and pinned no-LARP Series X settings.' >&2
        exit 2
    }
    prebuilt_role=candidate
fi
verify_ab_inputs() {
    [ "${WINMAC_PERF_AB:-0}" = 1 ] || return 0
    if [ -n "$wave_arm" ]; then
        verifier="$ROOT/tools/macos/larp-wave-pair-launch.sh"
        [ -f "$verifier" ] && [ ! -L "$verifier" ] && [ -O "$verifier" ] && [ -r "$verifier" ] ||
            { echo 'winmac.sh: wave-pair A/B verifier missing or unsafe.' >&2; exit 69; }
        /bin/sh "$verifier" --verify "$wave_arm" || exit 69
        return 0
    fi
    metadata="$ROOT/target/shader-replace"
    path_in_wine() { printf 'Z:%s' "$(printf '%s' "$1" | /usr/bin/tr '/' '\\')"; }
    case "$prebuilt_role" in
        baseline) arm=A ;;
        candidate) arm=B ;;
    esac
    pairs="$HOME/Library/Application Support/WinMac Beta Diagnostics"
    pair="$pairs/pair-mqcsmhmr"
    if [ -n "$direct_fg" ]; then
        [ "$direct_fg" = 0 ] || arm=B
        pair="$pairs/pair-o1sppumw"
        for p in "$pairs" "$pair" "$pair/A" "$pair/B"; do
            [ -d "$p" ] && [ ! -L "$p" ] && [ -O "$p" ] && [ "$(/usr/bin/stat -f %Lp "$p")" = 700 ] || {
                echo 'winmac.sh: direct-generated A/B checkpoint directory changed.' >&2; exit 69
            }
        done
    fi
    data="$pair/$arm"
    [ -n "$prebuilt" ] && [ "${WINMAC_CONSOLE:-}" = series-x ] &&
    [ "${WINMAC_SHADER_REPLACE:-}" = off ] && [ "${RAYS:-}" = 1 ] &&
    [ "${WINMAC_ASYNC_PRESENT:-}" = 1 ] && [ "${WINMAC_METALFX_FG:-}" = 1 ] &&
    [ "${WINMAC_FG_ADAPTIVE60:-}" = 0 ] &&
    [ "${WINMAC_SHADER_REPLACE_DIR:-}" = "$(path_in_wine "$metadata")" ] &&
    [ "${WINMAC_DATA_DIR:-}" = "$(path_in_wine "$data")" ] &&
    [ -d "$metadata" ] && [ ! -L "$metadata" ] && [ -O "$metadata" ] &&
    [ -d "$data" ] && [ ! -L "$data" ] && [ -O "$data" ] &&
    [ "$(/usr/bin/stat -f %Lp "$data")" = 700 ] || {
        echo 'winmac.sh: A/B settings or private checkpoint changed; refusing to launch.' >&2; exit 69
    }
    entries=$(/usr/bin/find "$metadata" -mindepth 1 -maxdepth 1 -print -quit) || exit 69
    links=$(/usr/bin/find "$data" -type l -print -quit) || exit 69
    [ -z "$entries$links" ] || {
        echo 'winmac.sh: A/B metadata contents changed or checkpoint holds a link; refusing to launch.' >&2; exit 69
    }
    if [ -n "$direct_fg" ]; then
        checkpoint_check="$ROOT/Beta/prepare-ab-data.sh"
        [ -f "$checkpoint_check" ] && [ ! -L "$checkpoint_check" ] && [ -O "$checkpoint_check" ] &&
        /bin/sh "$checkpoint_check" --verify-arm "$data" f96aaf6a9cb0bf6a706da623970d03af9fca0fb4f913cbd02464561dcec7b1a2 >/dev/null || {
            echo 'winmac.sh: direct-generated A/B selected checkpoint is not pristine.' >&2; exit 69
        }
    fi
}
verify_prebuilt_bridge() {
    if [ -z "$bridge_so$bridge_dll" ]; then return 0; fi
    [ -n "$prebuilt" ] && [ -n "$bridge_so" ] && [ -n "$bridge_dll" ] &&
    { [ "${BRIDGE_DIR:-}" = metal-beta-adaptive ] || [ -n "$direct_fg" ] || [ -n "$wave_arm" ]; } || {
        echo 'winmac.sh: bridge pinning requires both hashes and the existing Beta bridge.' >&2
        exit 2
    }
    if [ -n "$direct_fg$wave_arm" ]; then
        basedir="$ROOT/target/$BRIDGE_DIR"
        want_dll="Z:$(printf '%s' "$basedir/x86_64-windows/winmac_metal.dll" | /usr/bin/tr '/' '\\')"
        [ "${WINMAC_METAL_DLL:-}" = "$want_dll" ] && [ "${WINEDLLPATH:-}" = "$basedir:" ] || {
            echo 'winmac.sh: staged A/B DLL selection changed.' >&2; exit 69
        }
        # Repro's default has an empty trailing element; don't search additional paths.
        export WINEDLLPATH="$basedir"
        for p in "$basedir" "$basedir/x86_64-unix" "$basedir/x86_64-windows"; do
            [ -d "$p" ] && [ ! -L "$p" ] && [ -O "$p" ] && [ "$(/usr/bin/stat -f %Lp "$p")" = 700 ] || {
                echo 'winmac.sh: staged bridge directory changed.' >&2; exit 69
            }
        done
    fi
    if [ "$prebuilt_role" = ordinary-buffer-cache-v1 ]; then
        basedir="$ROOT/target/metal-beta-adaptive"
        want_dll="Z:$(printf '%s' "$basedir/x86_64-windows/winmac_metal.dll" | /usr/bin/tr '/' '\\')"
        [ "${WINMAC_METAL_DLL:-}" = "$want_dll" ] && [ "${WINEDLLPATH:-}" = "$basedir:" ] || {
            echo 'winmac.sh: ordinary Beta bridge DLL selection changed.' >&2; exit 69
        }
    fi
    for pin in "x86_64-unix/winmac_metal.so:$bridge_so" "x86_64-windows/winmac_metal.dll:$bridge_dll"; do
        bridge_path="$ROOT/target/$BRIDGE_DIR/${pin%:*}"
        [ -f "$bridge_path" ] && [ ! -L "$bridge_path" ] && [ -r "$bridge_path" ] || {
            echo 'winmac.sh: missing or unsafe prebuilt Metal bridge.' >&2; exit 1
        }
        if [ -n "$direct_fg$wave_arm" ]; then
            [ -O "$bridge_path" ] && [ "$(/usr/bin/stat -f %Lp "$bridge_path")" = 400 ] || {
                echo 'winmac.sh: staged bridge file permissions changed.' >&2; exit 69
            }
        fi
        bridge_actual=$(/usr/bin/shasum -a 256 "$bridge_path")
        [ "${bridge_actual%% *}" = "${pin##*:}" ] || {
            echo 'winmac.sh: prebuilt Metal bridge checksum changed; refusing to launch.' >&2; exit 1
        }
    done
}
verify_prebuilt() {
    actual=$(/usr/bin/shasum -a 256 "$prebuilt_exe")
    [ "${actual%% *}" = "$prebuilt" ] || {
        echo 'winmac.sh: installed prebuilt checksum changed; refusing to build or launch.' >&2
        exit 1
    }
}
if [ -n "$prebuilt" ]; then
    case "$prebuilt" in *[!0123456789abcdef]*) echo 'winmac.sh: invalid prebuilt SHA-256.' >&2; exit 2 ;; esac
    [ "${#prebuilt}" = 64 ] && [ "${CARGO_TARGET_DIR:-}" = "$ROOT/target" ] &&
    [ "${WINMAC_METAL:-0}" != 1 ] && [ -z "${WINMAC_SET:-}" ] || {
        echo 'winmac.sh: prebuilt mode needs this checkout target/ without a switch set or host bridge build.' >&2
        exit 2
    }
    verify_prebuilt
    if [ "$prebuilt_role" = ordinary-buffer-cache-v1 ]; then verify_prebuilt_bridge; fi
fi
export PATH="/opt/homebrew/opt/rustup/bin:$PATH"
if [ -z "${WINE:-}" ]; then
    WINE="$ROOT/target/wine-cx/bin/wine"
    [ -x "$WINE" ] || WINE="$HOME/Library/Caches/winmac-macos/target/wine-cx/bin/wine"
fi
[ -x "$WINE" ] || { echo "no Wine at $WINE: run tools/macos/build-crossover-wine.sh first" >&2; exit 1; }
[ -d "$(dirname "$WINE")/../lib/external/D3DMetal.framework" ] || {
    echo "D3DMetal is missing: copy the redist/lib folder of Apple's evaluation environment over $(dirname "$WINE")/../lib" >&2
    exit 1
}
# The 64-thread argument clamp is compiled at build time with the DXC that
# D3DMetal ships: CrossOver's own compiler refuses it, and without it the
# one-thread form runs instead. A WINMAC_HELPER_DXC already set wins.
DXC_LIB="$(dirname "$WINE")/../lib/external/D3DMetal.framework/Versions/A/Resources/libdxcompiler.dylib"
if [ -z "$prebuilt" ] && [ -z "${WINMAC_HELPER_DXC:-}" ] && [ -f "$DXC_LIB" ]; then
    # A build product of this checkout, as its target/ holds them.
    helper="$ROOT/target/dxc-d3dmetal"
    mkdir -p "$ROOT/target"
    if [ ! -x "$helper" ] || [ tools/macos/dxc-d3dmetal.sh -nt "$helper" ]; then
        sh tools/macos/dxc-d3dmetal.sh "$helper" || helper=
    fi
    if [ -n "$helper" ]; then
        export DXC_LIB WINMAC_HELPER_DXC="$helper"
    fi
fi
# CrossOver can run a Windows program as a named link to wine-preloader.
# MetalFX temporal upscaling checks that the running process has a valid code signature.
# Check all launchers on every start, including after a source build of Wine.
wine_loader="$(dirname "$WINE")/../lib/wine/x86_64-unix/wine"
for loader in "$WINE" "$wine_loader" "$wine_loader-preloader"; do
    [ -f "$loader" ] || continue
    codesign --verify "$loader" 2> /dev/null || codesign -f -s - "$loader" > /dev/null 2>&1 ||
        echo "winmac.sh: could not sign $loader; MetalFX temporal upscaling will fall back to spatial" >&2
done
if [ -n "$prebuilt" ]; then
    target_dir="$ROOT/target"
else
    if [ "${WINMAC_DIAGNOSTICS:-0}" = 1 ]; then
        cargo build --quiet --release -p winmac --features diagnostics --target "$TARGET"
    else
        cargo build --quiet --release -p winmac --target "$TARGET"
    fi
    # Ask Cargo where it built the executable, including any configured target directory.
    metadata=$(cargo metadata --format-version 1 --no-deps)
    target_dir=$(printf '%s\n' "$metadata" | /usr/bin/plutil -extract target_directory raw -o - -)
fi
# WINMAC_SET=<name> reads the switches in tools/macos/sets/<name>.txt (one
# NAME=value a line, # comments), as a named set testers can compare runs by.
# A variable already set in the environment wins over the set.
if [ -n "${WINMAC_SET:-}" ]; then
    case "$WINMAC_SET" in
        *[!A-Za-z0-9_-]*) echo "WINMAC_SET names a file in tools/macos/sets: $WINMAC_SET" >&2; exit 1 ;;
    esac
    applied=
    set_file="$ROOT/tools/macos/sets/$WINMAC_SET.txt"
    [ -f "$set_file" ] || { echo "no switch set $WINMAC_SET: the sets are $(ls "$ROOT/tools/macos/sets" | sed 's/\.txt$//' | tr '\n' ' ')" >&2; exit 1; }
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        name=${line%%=*}
        case "$name" in
            WINMAC_*|WINE*) ;;
            *) echo "$set_file: not a WINMAC_ or WINE variable: $line" >&2; exit 1 ;;
        esac
        if ! printenv "$name" > /dev/null; then
            export "$name=${line#*=}"
        fi
        applied="${applied:+$applied }$name=$(printenv "$name")"
    done < "$set_file"
    echo "switch set $WINMAC_SET: $applied" >&2
fi
export WINEPREFIX="${WINEPREFIX:-$ROOT/target/wineprefix-play}"
export WINEDEBUG="${WINEDEBUG:--all}"
export WINEDLLOVERRIDES="mscoree,mshtml=;winedbg.exe=d;d3d12,d3d12core,dxgi=b${WINEDLLOVERRIDES:+;$WINEDLLOVERRIDES}"
# Rosetta tells the game about AVX and AVX2, which it may check for.
export ROSETTA_ADVERTISE_AVX=1
# WINMAC_METAL=1: the native Metal bridge (docs/metal/). Builds the Mac-side
# dylib and injects it into Wine's process; winmac.exe connects to it through
# the file WINMAC_METAL_BOX names.
# A macOS path is turned into the Wine one (Z: is the Mac's /): the title profile
# (WINMAC_TITLE_PROFILE), and any argument that names an existing file or folder.
case "${WINMAC_TITLE_PROFILE:-}" in /*) WINMAC_TITLE_PROFILE="Z:$(printf '%s' "$WINMAC_TITLE_PROFILE" | tr '/' '\\')"; export WINMAC_TITLE_PROFILE ;; esac
for arg in "$@"; do
    case "$arg" in
        /*) [ -e "$arg" ] && arg="Z:$(printf '%s' "$arg" | tr '/' '\\')" ;;
    esac
    set -- "$@" "$arg"
    shift
done
engine="$target_dir/$TARGET/release/winmac.exe"
if [ -n "$prebuilt" ]; then engine="$prebuilt_exe"; fi
set -- "$WINE" "$engine" "$@"
if [ "${WINMAC_METAL:-0}" = 1 ]; then
    cargo build --quiet --release -p winmac-metal-host --target x86_64-apple-darwin
    export WINMAC_METAL_BOX="$target_dir/metal-box.txt"
    rm -f "$WINMAC_METAL_BOX" "${WINMAC_METAL_BOX%.txt}.claimed"
    set -- /usr/bin/env DYLD_INSERT_LIBRARIES="$target_dir/x86_64-apple-darwin/release/libwinmac_metal_host.dylib" "$@"
fi
if [ -n "$prebuilt" ]; then
    verify_prebuilt
    verify_prebuilt_bridge
    verify_ab_inputs
    if [ "$wave_arm" = G ]; then
        printf 'winmac.sh: sealed FG cost A/B MetalFX_FG=%s; isolated neutral winmac settings, no build.\n' "$WINMAC_METALFX_FG" >&2
    fi
    if [ "$wave_arm" = F ]; then
        printf 'winmac.sh: sealed X2 pacing A/B mode=%s; runtime and 120Hz display preflight verified, no build.\n' "$WINMAC_FG_X2_PACE_EXPERIMENT" >&2
    fi
    if [ "$wave_arm" = E ]; then
        printf 'winmac.sh: sealed D16 clear A/B elide=%s; verified, no build.\n' "$WINMAC_METAL_D16_CLEAR_ELIDE" >&2
    fi
    if [ "$wave_arm" = N ]; then
        printf 'winmac.sh: sealed title scheduling A/B recording_workers=%s; verified, no build.\n' "$WINMAC_SUBRENDER_WORKERS" >&2
    fi
    if [ "$wave_arm" = K ] && [ "${WINMAC_BETA_922E_WAVEPACK:-}" = 1 ]; then
        # Not an authentication secret. Issue only after the mandatory second byte/path verification.
        export WINMAC_BETA_922E_SEALED_ARM=winmac-beta-shadow922e-v1-B
    fi
    if [ -n "$direct_fg" ]; then
        printf 'winmac.sh: direct-generated A/B direct=%s with both staged bridge hashes verified.\n' "$direct_fg" >&2
    fi
    if [ -n "$bridge_so" ]; then
        printf 'winmac.sh: %s engine; prebuilt bridge hashes verified.\n' "$prebuilt_role" >&2
    fi
    printf 'winmac.sh: prebuilt SHA-256 %s verified (no build).\n' "$prebuilt" >&2
fi
exec "$@"
