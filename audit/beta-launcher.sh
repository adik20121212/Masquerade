#!/bin/bash
# One local Beta build; only the console/render profile changes.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
profile="${1:-series-s}"
check=0
diagnostic=0
msync=0
no_larp=0
no_rt_positions=0
direct_generated=
candidate=0
ab_baseline=0
tracing_only=0
wave_pair=
wave_arm=
wave_data=
wave_smoke=0
resolve34=
rt_positions_ab=
shadow922e_ab=
rt_decode_scope_ab=
rays_mode_ab=
subrender_ab=
d16_clear_ab=
x2_pacing_ab=
fg_cost_ab=
rays=1
capture_seconds=
async_present=1
frame_generation=1
if [[ $# -gt 0 ]]; then shift; fi
for arg in "$@"; do
    case "$arg" in
        --check) [[ "$check" == 0 ]] || { echo 'Duplicate --check.' >&2; exit 2; }; check=1 ;;
        --diagnostic) [[ "$diagnostic" == 0 ]] || { echo 'Duplicate --diagnostic.' >&2; exit 2; }; diagnostic=1 ;;
        --msync) [[ "$msync" == 0 ]] || { echo 'Duplicate --msync.' >&2; exit 2; }; msync=1 ;;
        --no-larp) [[ "$no_larp" == 0 ]] || { echo 'Duplicate --no-larp.' >&2; exit 2; }; no_larp=1 ;;
        --no-rt-positions) [[ "$no_rt_positions" == 0 ]] || { echo "Duplicate --no-rt-positions." >&2; exit 2; }; no_rt_positions=1 ;;
        --direct-generated=0|--direct-generated=1)
            [[ -z "$direct_generated" ]] || { echo "Duplicate --direct-generated." >&2; exit 2; }
            direct_generated="${arg#*=}" ;;
        --ab-baseline) [[ "$ab_baseline" == 0 ]] || { echo "Duplicate --ab-baseline." >&2; exit 2; }; ab_baseline=1 ;;
        --candidate) [[ "$candidate" == 0 ]] || { echo "Duplicate --candidate." >&2; exit 2; }; candidate=1 ;;
        --tracing-only) [[ "$tracing_only" == 0 ]] || { echo 'Duplicate --tracing-only.' >&2; exit 2; }; tracing_only=1 ;;
        --fg-cost-ab=on|--fg-cost-ab=off)
            [[ -z "$fg_cost_ab" ]] || { echo 'Duplicate --fg-cost-ab.' >&2; exit 2; }
            fg_cost_ab="${arg#*=}" ;;
        --x2-pacing-ab=baseline|--x2-pacing-ab=120hz)
            [[ -z "$x2_pacing_ab" ]] || { echo 'Duplicate --x2-pacing-ab.' >&2; exit 2; }
            x2_pacing_ab="${arg#*=}" ;;
        --d16-clear-ab=0|--d16-clear-ab=1)
            [[ -z "$d16_clear_ab" ]] || { echo 'Duplicate --d16-clear-ab.' >&2; exit 2; }
            d16_clear_ab="${arg#*=}" ;;
        --subrender-ab=8|--subrender-ab=5)
            [[ -z "$subrender_ab" ]] || { echo 'Duplicate --subrender-ab.' >&2; exit 2; }
            subrender_ab="${arg#*=}" ;;
        --rays-mode-ab=1|--rays-mode-ab=0)
            [[ -z "$rays_mode_ab" ]] || { echo 'Duplicate --rays-mode-ab.' >&2; exit 2; }
            rays_mode_ab="${arg#*=}" ;;
        --rt-decode-scope-ab=0|--rt-decode-scope-ab=1)
            [[ -z "$rt_decode_scope_ab" ]] || { echo 'Duplicate --rt-decode-scope-ab.' >&2; exit 2; }
            rt_decode_scope_ab="${arg#*=}" ;;
        --shadow922e-ab=0|--shadow922e-ab=1)
            [[ -z "$shadow922e_ab" ]] || { echo 'Duplicate --shadow922e-ab.' >&2; exit 2; }
            shadow922e_ab="${arg#*=}" ;;
        --rt-positions-ab=256|--rt-positions-ab=0)
            [[ -z "$rt_positions_ab" ]] || { echo 'Duplicate --rt-positions-ab.' >&2; exit 2; }
            rt_positions_ab="${arg#*=}" ;;
        --resolve34-ab=0|--resolve34-ab=1)
            [[ -z "$resolve34" ]] || { echo 'Duplicate --resolve34-ab.' >&2; exit 2; }
            resolve34="${arg#*=}" ;;
        --wave-pair-smoke)
            [[ "$wave_smoke" == 0 ]] || { echo 'Duplicate --wave-pair-smoke.' >&2; exit 2; }
            wave_smoke=1 ;;
        --larp-wave-pair=*)
            [[ -z "$wave_pair" ]] || { echo 'Duplicate --larp-wave-pair.' >&2; exit 2; }
            wave_pair="${arg#*=}"
            [[ -n "$wave_pair" ]] || { echo 'Use --larp-wave-pair=off or an absolute private overlay folder.' >&2; exit 2; } ;;
        --sync-present) [[ "$async_present" == 1 ]] || { echo 'Duplicate --sync-present.' >&2; exit 2; }; async_present=0 ;;
        --no-fg) [[ "$frame_generation" == 1 ]] || { echo 'Duplicate --no-fg.' >&2; exit 2; }; frame_generation=0 ;;
        *) echo 'Usage: Start.command [series-s|series-x] [--check] [--msync: normal Series X only] [--no-larp: Series X only] [--diagnostic [--no-larp [--ab-baseline|--candidate|--direct-generated=0|--direct-generated=1|--wave-pair-smoke|--resolve34-ab=0|--resolve34-ab=1|--rt-positions-ab=256|--rt-positions-ab=0|--shadow922e-ab=0|--shadow922e-ab=1|--rt-decode-scope-ab=0|--rt-decode-scope-ab=1|--rays-mode-ab=1|--rays-mode-ab=0|--subrender-ab=8|--subrender-ab=5|--d16-clear-ab=0|--d16-clear-ab=1|--x2-pacing-ab=baseline|--x2-pacing-ab=120hz|--fg-cost-ab=on|--fg-cost-ab=off] [--no-rt-positions]|--tracing-only [--larp-wave-pair=off|DIR]|--sync-present [--no-fg]]: Series X only]' >&2; exit 2 ;;
    esac
done
if [[ "$msync" == 1 && ( "$profile" != series-x || "$diagnostic" != 0 ) ]]; then
    echo '--msync is only for normal Series X, optionally with --no-larp; never combine it with diagnostics.' >&2
    exit 2
fi
if [[ "$wave_smoke" == 1 ]]; then
    [[ "$diagnostic" == 1 && "$profile" == series-x && "$no_larp" == 1 &&
        -z "$wave_pair" && "$tracing_only" == 0 && "$async_present" == 1 &&
        "$frame_generation" == 1 && -z "$direct_generated" && "$candidate" == 0 &&
        "$ab_baseline" == 0 && "$no_rt_positions" == 0 ]] ||
        { echo 'Wave-pair smoke requires Series X diagnostics, --no-larp and stock async ×2 without other experiments.' >&2; exit 2; }
    wave_arm=S
    capture_seconds=30
fi
if [[ -n "$shadow922e_ab$rt_decode_scope_ab$rays_mode_ab$subrender_ab$d16_clear_ab$x2_pacing_ab$fg_cost_ab" ]]; then
    [[ ( -z "$shadow922e_ab" || -z "$rt_decode_scope_ab" ) &&
       ( -z "$rays_mode_ab" || -z "$shadow922e_ab$rt_decode_scope_ab" ) &&
       ( -z "$subrender_ab" || -z "$shadow922e_ab$rt_decode_scope_ab$rays_mode_ab" ) &&
       ( -z "$d16_clear_ab" || -z "$shadow922e_ab$rt_decode_scope_ab$rays_mode_ab$subrender_ab" ) &&
       ( -z "$x2_pacing_ab" || -z "$shadow922e_ab$rt_decode_scope_ab$rays_mode_ab$subrender_ab$d16_clear_ab" ) &&
       ( -z "$fg_cost_ab" || -z "$shadow922e_ab$rt_decode_scope_ab$rays_mode_ab$subrender_ab$d16_clear_ab$x2_pacing_ab" ) ]] ||
        { echo 'Choose only one sealed runtime experiment.' >&2; exit 2; }
    [[ "$diagnostic" == 1 && "$profile" == series-x && "$no_larp" == 1 &&
        -z "$resolve34$rt_positions_ab$direct_generated$wave_pair" && "$wave_smoke" == 0 &&
        "$tracing_only" == 0 && "$async_present" == 1 && "$frame_generation" == 1 &&
        "$candidate" == 0 && "$ab_baseline" == 0 && "$no_rt_positions" == 0 ]] ||
        { echo 'Sealed A/B requires Series X diagnostics, --no-larp and stock async ×2 without other experiments.' >&2; exit 2; }
    wave_arm=K
    [[ -z "$rt_decode_scope_ab" ]] || wave_arm=D
    if [[ -n "$rays_mode_ab" ]]; then
        wave_arm=Y
        rays="$rays_mode_ab"
    fi
    [[ -z "$subrender_ab" ]] || wave_arm=N
    [[ -z "$d16_clear_ab" ]] || wave_arm=E
    [[ -z "$x2_pacing_ab" ]] || wave_arm=F
    [[ -z "$fg_cost_ab" ]] || wave_arm=G
    capture_seconds=60
fi
if [[ -n "$resolve34$rt_positions_ab" ]]; then
    [[ -z "$resolve34" || -z "$rt_positions_ab" ]] ||
        { echo 'Choose only one sealed no-LARP A/B experiment.' >&2; exit 2; }
    [[ "$diagnostic" == 1 && "$profile" == series-x && "$no_larp" == 1 &&
        -z "$wave_pair" && "$wave_smoke" == 0 && "$tracing_only" == 0 &&
        "$async_present" == 1 && "$frame_generation" == 1 && -z "$direct_generated" &&
        "$candidate" == 0 && "$ab_baseline" == 0 && "$no_rt_positions" == 0 ]] ||
        { echo 'Sealed no-LARP A/B requires Series X diagnostics, --no-larp and stock async ×2 without other experiments.' >&2; exit 2; }
    wave_arm=R
    [[ -z "$rt_positions_ab" ]] || wave_arm=P
    capture_seconds=60
fi
if [[ -n "$wave_pair" ]]; then
    [[ "$diagnostic" == 1 && "$profile" == series-x && "$tracing_only" == 1 &&
        "$no_larp" == 0 && "$async_present" == 1 && "$frame_generation" == 1 ]] ||
        { echo 'Wave-pair A/B requires Series X diagnostics, tracing-only, and stock async ×2.' >&2; exit 2; }
    wave_arm=A
    if [[ "$wave_pair" != off ]]; then
        [[ "$wave_pair" == /* && -d "$wave_pair" && ! -L "$wave_pair" && -O "$wave_pair" &&
            "$(/usr/bin/stat -f %Lp "$wave_pair")" == 700 ]] ||
            { echo 'Invalid private LARP wave-pair overlay folder.' >&2; exit 69; }
        wave_arm=B
    fi
fi
if [[ "$diagnostic" == 1 && "$profile" != series-x ]]; then
    echo 'The diagnostic run is for Beta Series X only.' >&2; exit 2
fi
if [[ "$no_rt_positions" == 1 &&
      ( "$diagnostic" != 1 || "$profile" != series-x || "$no_larp" != 1 ||
        "$tracing_only" != 0 || "$async_present" != 1 || "$frame_generation" != 1 ) ]]; then
    echo '--no-rt-positions requires series-x --diagnostic --no-larp with stock async x2.' >&2
    exit 2
fi
if [[ "$tracing_only" == 1 &&
      ( "$diagnostic" != 1 || "$profile" != series-x ||
        "$no_larp" != 0 || "$async_present" != 1 || "$frame_generation" != 1 ) ]]; then
    echo '--tracing-only requires series-x --diagnostic with stock async x2; do not combine with --no-larp, --sync-present or --no-fg.' >&2
    exit 2
fi
if [[ -n "$direct_generated" &&
      ( "$diagnostic" != 1 || "$profile" != series-x || "$no_larp" != 1 ||
        "$tracing_only" != 0 || "$async_present" != 1 || "$frame_generation" != 1 ||
        "$no_rt_positions" != 0 || "$ab_baseline" != 0 || "$candidate" != 0 ) ]]; then
    echo '--direct-generated=0|1 requires series-x --diagnostic --no-larp with stock async x2; do not combine A/B experiments.' >&2
    exit 2
fi
if [[ "$candidate" == 1 && "$ab_baseline" == 1 ]]; then
    echo "Choose only one A/B engine." >&2; exit 2
fi
if [[ ( "$candidate" == 1 || "$ab_baseline" == 1 ) &&
      ( "$diagnostic" != 1 || "$profile" != series-x || "$no_larp" != 1 ||
        "$tracing_only" != 0 || "$async_present" != 1 || "$frame_generation" != 1 ) ]]; then
    echo 'A/B requires series-x --diagnostic --no-larp with stock async x2.' >&2
    exit 2
fi
if [[ "$no_larp" == 1 && "$profile" != series-x ]]; then
    echo '--no-larp requires series-x.' >&2; exit 2
fi
ordinary_cache=0
# Preserve the installed PE for diagnostics; msync remains an ordinary profile.
[[ "$diagnostic" != 0 ]] || ordinary_cache=1
normal_no_larp=0
if [[ "$no_larp" == 1 && "$diagnostic" == 0 ]]; then
    normal_no_larp=1
fi
if [[ "$async_present" == 0 && ( "$diagnostic" != 1 || "$profile" != series-x || "$no_larp" != 0 ) ]]; then
    echo '--sync-present requires series-x --diagnostic with LARP enabled.' >&2; exit 2
fi
if [[ "$frame_generation" == 0 && ( "$diagnostic" != 1 || "$profile" != series-x || "$no_larp" != 0 || "$async_present" != 0 ) ]]; then
    echo '--no-fg requires series-x --diagnostic --sync-present with LARP enabled.' >&2; exit 2
fi
case "$profile" in
    series-s) label='Series S | 720p → 1080p → Retina'; mode=s ;;
    series-x) label='Series X | native 1080p → Retina'; mode=x ;;
    *) echo 'Choose series-s or series-x.' >&2; exit 2 ;;
esac
[[ "$(git branch --show-current)" == beta ]] || { echo 'Switch to the Beta checkout first.' >&2; exit 1; }
bridge=metal-beta-adaptive
if [[ -n "$wave_arm" ]]; then
    wave_verifier="$root/tools/macos/larp-wave-pair-launch.sh"
    [[ -f "$wave_verifier" && ! -L "$wave_verifier" && -O "$wave_verifier" && -r "$wave_verifier" ]] ||
        { echo 'Wave-pair A/B verifier is missing or unsafe.' >&2; exit 69; }
    wave_pin_args=(--pins "$wave_arm")
    case "$wave_arm" in
        B) wave_pin_args+=("$wave_pair") ;;
        R) wave_pin_args+=("$resolve34") ;;
        P) wave_pin_args+=("$rt_positions_ab") ;;
        K) wave_pin_args+=("$shadow922e_ab") ;;
        D) wave_pin_args+=("$rt_decode_scope_ab") ;;
        Y) wave_pin_args+=("$rays_mode_ab") ;;
        N) wave_pin_args+=("$subrender_ab") ;;
        E) wave_pin_args+=("$d16_clear_ab") ;;
        F) wave_pin_args+=("$x2_pacing_ab") ;;
        G) wave_pin_args+=("$fg_cost_ab") ;;
    esac
    wave_pins="$(/bin/sh "$wave_verifier" "${wave_pin_args[@]}")" || exit 69
    IFS=' ' read -r wave_pe wave_so wave_dll wave_checkpoint_pair wave_stock <<< "$wave_pins"
    bridge=metal-beta-larp-wave-pair-v1
    [[ "$wave_arm" != K && "$wave_arm" != D && "$wave_arm" != Y && "$wave_arm" != N && "$wave_arm" != G ]] || bridge=metal-beta-shadow922e-ab-v1
    [[ "$wave_arm" != E ]] || bridge=metal-beta-d16-clear-ab-v1
    [[ "$wave_arm" != F ]] || bridge=metal-beta-x2-pacing-ab-v1
fi
if [[ -n "$direct_generated" ]]; then
    bridge=metal-beta-direct-generated-compile-93a90407
    for d in "$root/target/$bridge" "$root/target/$bridge/x86_64-unix" "$root/target/$bridge/x86_64-windows"; do
        [[ -d "$d" && ! -L "$d" && -O "$d" && "$(/usr/bin/stat -f %Lp "$d")" == 700 ]] ||
            { echo 'Direct-generated A/B refused: staged bridge directory is not private.' >&2; exit 69; }
    done
fi
metal="$root/target/$bridge"
bin="$root/target/x86_64-pc-windows-gnullvm/release/winmac.exe"
wine="$root/target/wine-cx/bin/wine"
game="${WINMAC_AUDIT_GAME_EXE:?Set a local path to your own game executable}"
pack="$HOME/Downloads/Larp/bin/shader-replace"
for f in "$game" "$bin" "$wine" "$metal/x86_64-unix/winmac_metal.so" "$metal/x86_64-windows/winmac_metal.dll"; do
    [[ -r "$f" && -s "$f" ]] || { printf 'Missing or unreadable: %s\n' "$f" >&2; exit 1; }
done
[[ -x "$wine" && "$root/Beta/winmac.exe" -ef "$bin" ]] || { echo 'Wrong Beta executable or Wine.' >&2; exit 1; }
if [[ "$ordinary_cache" == 1 ]]; then
    stage="$root/Beta/.ordinary-buffer-cache-v1"
    bin="$stage/winmac.exe"
    [[ -d "$stage" && ! -L "$stage" && -O "$stage" && "$(/usr/bin/stat -f %Lp "$stage")" == 700 &&
       -f "$bin" && ! -L "$bin" && -O "$bin" && -r "$bin" && "$(/usr/bin/stat -f %Lp "$bin")" == 400 ]] ||
        { echo 'Ordinary Beta buffer cache refused: missing or unsafe sealed PE.' >&2; exit 69; }
fi
case "$wave_arm" in
    R|P) bin="$root/Beta/.resolve34-ab-v1/winmac.exe" ;;
    K|D|Y|N|E|F|G) bin="$root/Beta/.shadow922e-ab-v1/winmac.exe" ;;
    A|B|S) bin="$root/Beta/.larp-wave-pair-v1/winmac.exe" ;;
esac

if [[ "$no_larp" == 0 ]]; then
    # Validate the entire installed pack even when the diagnostic picks a subset.
    base="$(find "$pack" -maxdepth 1 -type f -name '*.dxil' -exec basename {} + | LC_ALL=C sort)"
    heap="$(find "$pack/heap-2097152" -maxdepth 1 -type f -name '*.dxil' -exec basename {} + | LC_ALL=C sort)"
    hashes="$(printf '%s\n' "$base" | sed -En 's/^([0-9a-f]{16})\.(compute|pixel|mesh|vertex)\.dxil$/\1/p' | LC_ALL=C sort -u)"
    count="$(printf '%s\n' "$hashes" | awk 'NF { n++ } END { print n+0 }')"
    base_count="$(printf '%s\n' "$base" | awk 'NF { n++ } END { print n+0 }')"
    files="$(find "$pack" -type f -name '*.dxil' | awk 'END { print NR }')"
    if [[ "$count" -ne 87 || "$base_count" -ne 87 || "$base" != "$heap" || "$files" -ne 176 ]]; then
        echo "Incomplete LARP pack: $count shader IDs, $base_count base files, $files total. Expected 87 matched base/heap IDs and 176 total variants." >&2
        exit 1
    fi
    shader_label='LARP'
    if [[ "$tracing_only" == 1 ]]; then
        selector="$root/Beta/larp-tracing-ids.sh"
        [[ -f "$selector" && ! -L "$selector" && -O "$selector" && -r "$selector" ]] ||
            { echo 'Tracing-only diagnostic refused: missing or unsafe selector.' >&2; exit 69; }
        selected="$(/bin/sh "$selector" "$pack")" || exit 1
        hashes="$(printf '%s\n' "$selected" | /usr/bin/tr ',' '\n')"
        count="$(printf '%s\n' "$hashes" | awk 'NF { n++ } END { print n+0 }')"
        [[ "$count" == 64 ]] || { echo 'Expected 64 tracing shader IDs.' >&2; exit 1; }
        if [[ -n "$wave_arm" ]]; then
            tracing_manifest="$(printf '%s' "$selected" | /usr/bin/shasum -a 256)"
            [[ "${tracing_manifest%% *}" == a20b7e008cdbdebd2343d72a0f01cc9e5ab7489f9bccc6ea1dd3c090d7482588 ]] ||
                { echo 'Wave-pair A/B refused: approved 64-ID manifest changed.' >&2; exit 69; }
        fi
        shader_label='LARP tracing-only'
    fi
else
    shader_label='No LARP'
    count=0
    files=0
fi

# Same clean environment for --check and the actual launch. A Terminal
# export from an older experiment cannot swap the bridge or enable Adaptive.
winpath() { printf 'Z:%s' "$(printf '%s' "$1" | tr '/' '\\')"; }
# The ordinary --no-fg guard remains active. Only the sealed FG-cost lane
# below proves a normalized, independently cloned settings file in each arm.
metal_fg="$frame_generation"
if [[ "$wave_arm" == G && "$fg_cost_ab" == off ]]; then metal_fg=0; fi
env_args=(
    "HOME=$HOME" "USER=${USER:-$(id -un)}" "LOGNAME=${LOGNAME:-$(id -un)}"
    "TMPDIR=${TMPDIR:-/tmp}" "PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    "CARGO_TARGET_DIR=$root/target" "WINE=$wine" "WINEPREFIX=$root/target/wineprefix-play"
    "BRIDGE_DIR=$bridge" "WINMAC_METAL_DLL=$(winpath "$metal/x86_64-windows/winmac_metal.dll")"
    "WINMAC_GPU=metal" "WINMAC_CONSOLE=$profile" "WINMAC_METAL_PROTECT_TARGETS=1"
    "WINMAC_ASYNC_PRESENT=$async_present" "WINMAC_FG_ADAPTIVE60=0" "WINMAC_METALFX_FG=$metal_fg"
    "WINMAC_METAL_RETINA=1" "WINMAC_METAL_DISPLAY_SYNC=0" "WINMAC_FIDELITYFX_METALFX=temporal"
    "RAYS=$rays"
)
if [[ "$no_larp" == 0 ]]; then
    env_args+=("WINMAC_SHADER_REPLACE=$(printf '%s\n' "$hashes" | paste -sd, -)"
              "WINMAC_SHADER_REPLACE_DIR=$(winpath "$pack")")
else
    # Explicitly set, so rays.sh cannot fill in a default replacement list.
    env_args+=("WINMAC_SHADER_REPLACE=off")
    if [[ "$no_rt_positions" == 1 ]]; then
        # The measured no-LARP baseline kept ~2,801 triangle copies (~190 MiB).
        # Replacements are the only shader consumers. Keep AS builds, refits,
        # queries for their sizes, and the RAYS mode unchanged.
        env_args+=("WINMAC_METAL_RT_POSITIONS_MB=0")
    fi
    if [[ "$normal_no_larp" == 1 ]]; then
        # With replacements off, .views can still affect shader classification.
        # Use the same owned empty folder as the tests, never a fallback.
        metadata="$root/target/shader-replace"
        verify_normal_metadata() {
            [[ "$(pwd -P)" == "$root" ]] || return 1
            local d mode sibling entries
            for d in "$root/target" "$metadata"; do
                [[ -d "$d" && ! -L "$d" && -O "$d" && -r "$d" && -x "$d" ]] || return 1
                mode="$(/usr/bin/stat -f %Lp "$d")" || return 1
                (( (8#$mode & 8#022) == 0 )) || return 1
                /bin/ls -lde "$d" | /usr/bin/awk 'END { exit (NR != 1) }' || return 1
            done
            for sibling in "$(dirname "$bin")/shader-replace" "$(dirname "$game")/shader-replace"; do
                [[ ! -e "$sibling" && ! -L "$sibling" ]] || return 1
            done
            entries="$(/usr/bin/find "$metadata" -mindepth 1 -maxdepth 1 -print -quit)" || return 1
            [[ -z "$entries" ]]
        }
        verify_normal_metadata ||
            { echo 'Series X No LARP refused: missing, nonempty or unsafe replacement metadata.' >&2; exit 69; }
        env_args+=("WINMAC_SHADER_REPLACE_DIR=$(winpath "$metadata")" "WINMAC_METAL_RT_POSITIONS_MB=0")
    fi
    if [[ "$ab_baseline" == 1 || "$candidate" == 1 || -n "$direct_generated" ]]; then
        # walks() reads .views independently of replacement selection. Both
        # benchmark arms must use the same empty folder as the original control.
        metadata="$root/target/shader-replace"
        [[ ! -d "$(dirname "$bin")/shader-replace" && -d "$metadata" && ! -L "$metadata" &&
            -O "$metadata" && -r "$metadata" && -x "$metadata" ]] ||
            { echo 'No-LARP diagnostic refused: baseline metadata directory changed.' >&2; exit 69; }
        entries="$(/usr/bin/find "$metadata" -mindepth 1 -maxdepth 1 -print -quit)" || exit 69
        [[ -z "$entries" ]] || { echo 'No-LARP diagnostic refused: baseline metadata is not empty.' >&2; exit 69; }
        env_args+=("WINMAC_SHADER_REPLACE_DIR=$(winpath "$metadata")")
        # These writable directories were independently seeded from one save
        # snapshot. Never fall back to the ordinary WinMac data directory.
        pairs="$HOME/Library/Application Support/WinMac Beta Diagnostics"
        pair="$pairs/pair-mqcsmhmr"
        if [[ -n "$direct_generated" ]]; then
            pair="$pairs/pair-o1sppumw"
            env_args+=("WINMAC_FG_DIRECT_GENERATED=$direct_generated"
                      "WINMAC_FG_X2_LATE_DROP=0" "WINMAC_METALFX_RGB9E5_FAST=0")
        fi
        for p in "$pairs" "$pair" "$pair/A" "$pair/B"; do
            [[ -d "$p" && ! -L "$p" && -O "$p" && "$(/usr/bin/stat -f %Lp "$p")" == 700 ]] ||
                { echo 'A/B refused: missing or unsafe private checkpoint directories.' >&2; exit 69; }
        done
        [[ ! "$pair/A" -ef "$pair/B" ]] ||
            { echo 'A/B refused: checkpoint directories are not independent.' >&2; exit 69; }
        ab_arm=A
        [[ "$candidate" != 1 && "$direct_generated" != 1 ]] || ab_arm=B
        ab_data="$pair/$ab_arm"
        settings="$ab_data/7952987A/settings.ini"
        [[ -f "$settings" && ! -L "$settings" && -O "$settings" && -r "$settings" && -w "$settings" ]] ||
            { echo 'A/B refused: isolated checkpoint settings missing or unsafe.' >&2; exit 69; }
        links="$(/usr/bin/find "$ab_data" -type l -print -quit)" || exit 69
        [[ -z "$links" ]] || { echo 'A/B refused: links in isolated checkpoint.' >&2; exit 69; }
        if [[ -n "$direct_generated" ]]; then
            checkpoint_check="$root/Beta/prepare-ab-data.sh"
            [[ -f "$checkpoint_check" && ! -L "$checkpoint_check" && -O "$checkpoint_check" && -r "$checkpoint_check" ]] ||
                { echo 'Direct-generated A/B refused: missing or unsafe checkpoint verifier.' >&2; exit 69; }
            /bin/sh "$checkpoint_check" --verify-arm "$ab_data" f96aaf6a9cb0bf6a706da623970d03af9fca0fb4f913cbd02464561dcec7b1a2 >/dev/null ||
                { echo 'Direct-generated A/B refused: selected checkpoint is not pristine.' >&2; exit 69; }
        fi
        env_args+=("WINMAC_DATA_DIR=$(winpath "$ab_data")" "WINMAC_PERF_AB=1")
    fi
fi
if [[ -n "$wave_arm" ]]; then
    copy_arm="$wave_arm"
    if [[ "$wave_arm" == S || "$wave_arm" == R || "$wave_arm" == P || "$wave_arm" == K || "$wave_arm" == D || "$wave_arm" == Y || "$wave_arm" == N || "$wave_arm" == E || "$wave_arm" == F || "$wave_arm" == G ]]; then
        # No LARP lookup, even if the pack happens to be installed.
        copy_arm=A
        if [[ "$wave_arm" == R ]]; then
            [[ "$resolve34" == 0 ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=$resolve34")
        elif [[ "$wave_arm" == P ]]; then
            [[ "$rt_positions_ab" == 256 ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=$rt_positions_ab")
        elif [[ "$wave_arm" == K ]]; then
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=0")
            if [[ "$shadow922e_ab" == 1 ]]; then
                copy_arm=B
                env_args+=("WINMAC_BETA_922E_WAVEPACK=1"
                          "WINMAC_BETA_922E_WAVEPACK_DXIL=$(winpath "$root/Beta/.shadow922e-ab-v1/922e-wavepack.dxil")")
            fi
        elif [[ "$wave_arm" == D ]]; then
            [[ "$rt_decode_scope_ab" == 0 ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=0"
                      "WINMAC_METAL_RT_DECODE_SCOPE=$rt_decode_scope_ab")
        elif [[ "$wave_arm" == Y ]]; then
            [[ "$rays" == 1 ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=0" "WINMAC_METAL_NO_CACHE=1")
        elif [[ "$wave_arm" == N ]]; then
            [[ "$subrender_ab" == 8 ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=0" "WINMAC_METAL_NO_CACHE=1"
                      "WINMAC_SUBRENDER_WORKERS=$subrender_ab")
        elif [[ "$wave_arm" == E ]]; then
            [[ "$d16_clear_ab" == 0 ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=0" "WINMAC_METAL_NO_CACHE=1"
                      "WINMAC_METAL_D16_CLEAR_ELIDE=$d16_clear_ab")
        elif [[ "$wave_arm" == F ]]; then
            [[ "$x2_pacing_ab" == baseline ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=0" "WINMAC_METAL_NO_CACHE=1"
                      "WINMAC_FG_X2_PACE_EXPERIMENT=$x2_pacing_ab")
        elif [[ "$wave_arm" == G ]]; then
            [[ "$fg_cost_ab" == on ]] || copy_arm=B
            env_args+=("WINMAC_BETA_RESOLVE34_CLEAN=0" "WINMAC_METAL_RT_POSITIONS_MB=0" "WINMAC_METAL_NO_CACHE=1")
        fi
        env_args+=("WINMAC_SHADER_REPLACE_DIR=$(winpath "$root/target/shader-replace")")
    else
        env_args+=("WINMAC_LARP_STOCK_SHA256=$wave_stock")
    fi
    wave_data="$HOME/Library/Application Support/WinMac Beta Diagnostics/$wave_checkpoint_pair/$copy_arm"
    if [[ "$wave_arm" == Y ]]; then
        env_args+=("WINMAC_CACHE_DIR=$(winpath "$wave_data/rays-cache")")
    elif [[ "$wave_arm" == N ]]; then
        env_args+=("WINMAC_CACHE_DIR=$(winpath "$wave_data/scheduler-cache")")
    elif [[ "$wave_arm" == E ]]; then
        env_args+=("WINMAC_CACHE_DIR=$(winpath "$wave_data/d16-clear-cache")")
    elif [[ "$wave_arm" == F ]]; then
        env_args+=("WINMAC_CACHE_DIR=$(winpath "$wave_data/x2-pacing-cache")")
    elif [[ "$wave_arm" == G ]]; then
        env_args+=("WINMAC_CACHE_DIR=$(winpath "$wave_data/fg-cost-cache")")
    fi
    env_args+=("WINMAC_LARP_WAVE_PAIR_ARM=$wave_arm" "WINMAC_DATA_DIR=$(winpath "$wave_data")"
              "WINMAC_PERF_AB=1" "WINMAC_PREBUILT_EXE=$bin"
              "WINMAC_FG_X2_LATE_DROP=0" "WINMAC_METALFX_RGB9E5_FAST=0")
    if [[ "$wave_arm" == B ]]; then
        env_args+=("WINMAC_LARP_WAVE_PAIR_DIR=$(winpath "$wave_pair")")
    fi
fi
if [[ "$mode" == x ]]; then
    site="$(cat "$root/Beta/local-series-x-ffx-site.txt")"
    [[ "$site" =~ ^[[:xdigit:]]{1,8}:[[:xdigit:]]{60}$ ]] ||
        { echo 'Invalid local Series X FidelityFX route.' >&2; exit 1; }
    env_args+=("WINMAC_X_FFX_SITE=$site" "WINMAC_OUTPUT=1920x1080" "WINMAC_FIDELITYFX_NATIVE=1"
               "WINMAC_FIDELITYFX_TRACE=1" "RAYON_NUM_THREADS=1"
               "WINMAC_STATIC_SAMPLER_REUSE=0" "WINMAC_EXACT_U24_FLOAT=0")
else
    # No output/native-ratio override: use the verified Series S 720p internal profile.
    env_args+=("WINMAC_FG_PACING=balanced")
fi

# Keep experimental event handling local to this invocation; no inherited
# WINEMSYNC and no Cargo rebuild or changes to the installed renderer.
if [[ "$msync" == 1 ]]; then
    env_args+=("WINEMSYNC=1")
fi
if [[ "$diagnostic" == 1 || "$normal_no_larp" == 1 || "$msync" == 1 || "$ordinary_cache" == 1 ]]; then
    prebuilt=2e86ba9c9e478fe4af4bc99dfea65a0160dfeb3e4db7f3c51781e111f21764c1
    [[ -z "$wave_arm" ]] || prebuilt="$wave_pe"
    engine_role=baseline
    if [[ "$ordinary_cache" == 1 ]]; then
        prebuilt=77f0a478d81d27ab85b544f01f64a0de39555cb3a9a7ee18a8c5287dc54c2b9e
        engine_role=ordinary-buffer-cache-v1
        env_args+=("WINMAC_PREBUILT_ORDINARY_CACHE=1" "WINMAC_PREBUILT_EXE=$bin"
                  "WINMAC_METAL_BUFFER_CACHE=1" "WINMAC_METAL_VIEW_CACHE=1" "WINMAC_VIEW_INLINE=all")
    fi
    actual="$(/usr/bin/shasum -a 256 "$bin")"
    [[ "${actual%% *}" == "$prebuilt" ]] || {
        echo 'Installed Beta executable checksum changed. Pinned launch refused.' >&2; exit 1
    }
    if [[ "$candidate" == 1 ]]; then
        candidate_dir="$root/Beta/.performance-candidate"
        staged="$candidate_dir/winmac.exe"
        [[ -d "$candidate_dir" && ! -L "$candidate_dir" && -O "$candidate_dir" &&
            -f "$staged" && ! -L "$staged" && -O "$staged" && -r "$staged" ]] ||
            { echo 'Candidate diagnostic refused: missing or unsafe staged executable.' >&2; exit 69; }
        prebuilt=17b87ae18c983e68b6cfb4058d5c62cca703c8c4bd721466f649a4e21d3a212c
        actual="$(/usr/bin/shasum -a 256 "$staged")"
        [[ "${actual%% *}" == "$prebuilt" ]] ||
            { echo 'Candidate diagnostic refused: staged PE checksum differs.' >&2; exit 69; }
        bin="$staged"
        engine_role=candidate
        env_args+=("WINMAC_PREBUILT_EXE=$staged")
    fi
    bridge_so=eaee4439235d8728b1271e34f93eb884c79f3e2a185c644493e3f2bd1a5080af
    bridge_dll=fbcde25bd98a4313571c2c5272255e3c8c09471fa7f8b9407960562425ab5ff5
    if [[ -n "$wave_arm" ]]; then
        bridge_so="$wave_so"
        bridge_dll="$wave_dll"
        engine_role=wave-pair-v1
        [[ "$wave_arm" != R && "$wave_arm" != P ]] || engine_role=resolve34-ab-v1
        [[ "$wave_arm" != K && "$wave_arm" != D && "$wave_arm" != Y && "$wave_arm" != N && "$wave_arm" != E && "$wave_arm" != F && "$wave_arm" != G ]] || engine_role=shadow922e-ab-v1
    fi
    if [[ -n "$direct_generated" ]]; then
        bridge_so=e6fec46fe968215c34f60057394ad870d7fe95711068a576e76c282244cb0fc1
        bridge_dll=b5a8ceb57feaa8a6b9656fdef1ccd3a285bcfc13f47c49d1edf39fe435e3a7e2
    fi
    for pin in "x86_64-unix/winmac_metal.so:$bridge_so" "x86_64-windows/winmac_metal.dll:$bridge_dll"; do
        pathfile="$metal/${pin%:*}"
        [[ -f "$pathfile" && ! -L "$pathfile" && -r "$pathfile" ]] ||
            { echo 'Diagnostic launch refused: missing or unsafe prebuilt bridge.' >&2; exit 69; }
        if [[ -n "$direct_generated" ]]; then
            [[ -O "$pathfile" && "$(/usr/bin/stat -f %Lp "$pathfile")" == 400 ]] ||
                { echo 'Direct-generated A/B refused: staged bridge file is not private read-only.' >&2; exit 69; }
        fi
        actual="$(/usr/bin/shasum -a 256 "$pathfile")"
        [[ "${actual%% *}" == "${pin##*:}" ]] ||
            { echo 'Diagnostic launch refused: prebuilt bridge checksum differs.' >&2; exit 69; }
    done
    env_args+=("WINMAC_PREBUILT_BRIDGE_SO_SHA256=$bridge_so" "WINMAC_PREBUILT_BRIDGE_DLL_SHA256=$bridge_dll")
    env_args+=("WINMAC_PREBUILT_SHA256=$prebuilt")
    if [[ "$diagnostic" == 1 ]]; then
        env_args+=("WINMAC_METAL_SESSION_WATCH=1" "WINMAC_FG_DRAIN_PHASES=1" "WINMAC_METAL_HITCH_MS=120" "WINMAC_METAL_HITCH_STACKS=0")
    fi
fi
if [[ "$check" == 1 ]]; then
    /usr/bin/env -i "${env_args[@]}" /bin/bash -c '
        set -eu
        printf "Masquerade Beta | %s\n" "$1"
        printf "Engine: %s\nBridge: %s\n" "$2" "$3"
        printf "%s: %s shader IDs, %s DXIL files; RAYS=%s\n" "$6" "$4" "$5" "$RAYS"
        printf "GPU=%s profile=%s protect_targets=%s temporal=%s Retina=%s display_sync=%s\n" \
            "$WINMAC_GPU" "$WINMAC_CONSOLE" "$WINMAC_METAL_PROTECT_TARGETS" "$WINMAC_FIDELITYFX_METALFX" \
            "$WINMAC_METAL_RETINA" "$WINMAC_METAL_DISPLAY_SYNC"
        printf "MetalFX x2=%s Adaptive=%s async=%s pacing=%s output=%s FidelityFX_native=%s X_route_configured=%s\n" \
            "$WINMAC_METALFX_FG" "$WINMAC_FG_ADAPTIVE60" "$WINMAC_ASYNC_PRESENT" "${WINMAC_FG_PACING:-classic}" \
            "${WINMAC_OUTPUT:-title-default}" "${WINMAC_FIDELITYFX_NATIVE:-0}" "${WINMAC_X_FFX_SITE:+1}"
        printf "Diagnostic: session_watch=%s fg_drain_phases=%s hitch_ms=%s hitch_stacks=%s timeline=%s\n" \
            "${WINMAC_METAL_SESSION_WATCH:-0}" "${WINMAC_FG_DRAIN_PHASES:-0}" "${WINMAC_METAL_HITCH_MS:-0}" "${WINMAC_METAL_HITCH_STACKS:-0}" "${WINMAC_METAL_TIMELINE:-0}"
        if [[ "${WINMAC_PREBUILT_ORDINARY_CACHE:-0}" == 1 ]]; then
            printf "Ordinary Beta buffer cache: buffer=%s view=%s inline=%s\n" \
                "$WINMAC_METAL_BUFFER_CACHE" "$WINMAC_METAL_VIEW_CACHE" "$WINMAC_VIEW_INLINE"
        fi
        if [[ -n "${WINMAC_PREBUILT_SHA256:-}" ]]; then
            printf "Pinned %s engine SHA-256: %s (no build)\n" "$7" "$WINMAC_PREBUILT_SHA256"
            printf "Pinned Metal bridge SHA-256: %s / %s\n" "$WINMAC_PREBUILT_BRIDGE_SO_SHA256" "$WINMAC_PREBUILT_BRIDGE_DLL_SHA256"
        fi
        if [[ "${WINMAC_PERF_AB:-0}" == 1 ]]; then
            if [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == G ]]; then
                arm=A; [[ "$WINMAC_METALFX_FG" != 0 ]] || arm=B
                printf "FG cost A/B: arm=%s; FG=%s; same isolated neutral settings and warm cache; 60s after first 3D.\n" \
                    "$arm" "$WINMAC_METALFX_FG"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == F ]]; then
                arm=A; [[ "$WINMAC_FG_X2_PACE_EXPERIMENT" != 120hz ]] || arm=B
                printf "X2 pacing A/B: arm=%s; mode=%s; 120Hz built-in display preflight passed; isolated saves and cache; 60s after first 3D.\n" \
                    "$arm" "$WINMAC_FG_X2_PACE_EXPERIMENT"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == E ]]; then
                arm=A; [[ "$WINMAC_METAL_D16_CLEAR_ELIDE" != 1 ]] || arm=B
                printf "D16 clear A/B: arm=%s; elide=%s; no LARP; isolated saves and cache; 60s after first 3D.\n" \
                    "$arm" "$WINMAC_METAL_D16_CLEAR_ELIDE"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == N ]]; then
                arm=A; [[ "$WINMAC_SUBRENDER_WORKERS" != 5 ]] || arm=B
                printf "Title scheduling A/B: arm=%s; recording workers=%s; no LARP; isolated saves and cache; 60s after first 3D.\n" \
                    "$arm" "$WINMAC_SUBRENDER_WORKERS"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == Y ]]; then
                arm=A; [[ "$RAYS" != 0 ]] || arm=B
                printf "RAYS A/B: arm=%s; RAYS=%s; isolated cache; RT positions=0; no LARP; 60s after first 3D; lighting may differ.\n" "$arm" "$RAYS"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == D ]]; then
                arm=A; [[ "$WINMAC_METAL_RT_DECODE_SCOPE" != 1 ]] || arm=B
                printf "RT decode scope A/B: arm=%s; scope=%s; RT positions=0; 34fb and 922e off; no LARP; 60s after first 3D.\n" \
                    "$arm" "$WINMAC_METAL_RT_DECODE_SCOPE"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == K ]]; then
                arm=A; [[ "${WINMAC_BETA_922E_WAVEPACK:-}" != 1 ]] || arm=B
                printf "922e A/B: arm=%s; RT positions=0; 34fb off; no LARP; 60s after first 3D.\n" "$arm"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == P ]]; then
                arm=A; [[ "$WINMAC_METAL_RT_POSITIONS_MB" != 0 ]] || arm=B
                printf "RT positions A/B: arm=%s; positions=%s MiB; 34fb off; no LARP; isolated checkpoint; 60s after first 3D.\n" \
                    "$arm" "$WINMAC_METAL_RT_POSITIONS_MB"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == R ]]; then
                arm=A; [[ "$WINMAC_BETA_RESOLVE34_CLEAN" != 1 ]] || arm=B
                printf "34fb A/B: arm=%s; cleanup=%s; no LARP; isolated checkpoint; 60s after first 3D.\n" \
                    "$arm" "$WINMAC_BETA_RESOLVE34_CLEAN"
            elif [[ "${WINMAC_LARP_WAVE_PAIR_ARM:-}" == S ]]; then
                printf "Wave-pair smoke: sealed runtime, no LARP; isolated A checkpoint; graceful stop enabled on launch.\n"
            elif [[ -n "${WINMAC_LARP_WAVE_PAIR_ARM:-}" ]]; then
                printf "LARP wave-pair arm=%s; 64 tracing IDs; sealed runtime and pristine checkpoint; native Wave32 gate at PSO creation.\n" "$WINMAC_LARP_WAVE_PAIR_ARM"
                printf "Pinned stock LARP loader-visible manifest SHA-256: %s\n" "$WINMAC_LARP_STOCK_SHA256"
            elif [[ -n "${WINMAC_FG_DIRECT_GENERATED:-}" ]]; then
                arm=A; [[ "$WINMAC_FG_DIRECT_GENERATED" != 1 ]] || arm=B
                printf "Direct-generated A/B: arm=%s; direct=%s; telemetry=%s; isolated checkpoint; replacement metadata matched (empty).\n" \
                    "$arm" "$WINMAC_FG_DIRECT_GENERATED" "$WINMAC_FG_DRAIN_PHASES"
            else
                printf "A/B: isolated %s checkpoint; replacement metadata matched (empty).\n" "$7"
            fi
        fi
        if [[ "${WINMAC_METAL_RT_POSITIONS_MB:-}" == 0 && "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != P &&
              "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != K && "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != D &&
              "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != Y && "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != N &&
              "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != E && "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != F &&
              "${WINMAC_LARP_WAVE_PAIR_ARM:-}" != G ]]; then
            if [[ "${WINMAC_METAL_SESSION_WATCH:-0}" == 0 ]]; then
                printf "Optional Series X No LARP: empty metadata; RT positions pool off; native RT kept; standard local saves.\n"
            else
                printf "RT positions: disabled (--no-rt-positions); Metal acceleration structures unchanged.\n"
            fi
        fi
        if [[ "${WINEMSYNC:-}" == 1 ]]; then
            printf "Wine: WINEMSYNC=1 requested; the prefix must be idle at launch.\n"
        fi
        printf "Launcher inputs checked; game not started.\n"
    ' -- "$label" "$bin" "$metal" "$count" "$files" "$shader_label" "${engine_role:-}"
    exit 0
fi
if /bin/ps -axo command= | /usr/bin/awk '$1 ~ /winmac[.]exe$/ && $2=="run" { a=1 } END { exit !a }'; then
    echo 'Close the existing game first.' >&2
    exit 1
fi
if [[ "$msync" == 1 ]]; then
    # The mode belongs to the wineserver for this prefix. Only wait for
    # that server; timeout stops the waiter, not the running Wine session.
    /usr/bin/env -i "${env_args[@]}" /usr/bin/python3 -I -S - <<'PY_MSYNC'
import os, subprocess, sys
server = os.path.join(os.path.dirname(os.environ["WINE"]), "wineserver")
try:
    subprocess.run([server, "-w"], check=True, timeout=1)
except (OSError, subprocess.SubprocessError):
    print("MSync refused: WinMac prefix busy or unavailable. Close WinMac and retry; no servers stopped.", file=sys.stderr)
    sys.exit(69)
PY_MSYNC
fi
if [[ "$diagnostic" == 1 ]]; then
    if [[ "$frame_generation" == 0 ]]; then
        echo 'Actual --no-fg is disabled: it would modify shared Wine settings. --check is still available.' >&2
        exit 69
    fi
    supervisor="$root/Beta/supervise-diagnostic.py"
    desktop="$root/Beta/check-desktop.sh"
    [[ -f "$supervisor" && ! -L "$supervisor" && -O "$supervisor" && -r "$supervisor" ]] ||
        { echo 'Diagnostic launch refused: missing supervisor or unsafe helper.' >&2; exit 69; }
    [[ -f "$desktop" && ! -L "$desktop" && -O "$desktop" && -r "$desktop" ]] ||
        { echo 'Diagnostic launch refused: missing or unsafe desktop check.' >&2; exit 69; }
fi
printf '\033]0;Masquerade Beta | %s | %s + MetalFX x2\007' "$label" "$shader_label"
if [[ "$diagnostic" == 1 ]]; then
    ensure_diagnostic_log_root() (
        umask 077
        refuse_log_dir() { printf 'Diagnostic log: %s: %s\n' "$1" "$dir" >&2; exit 1; }
        dir="$HOME"
        [[ "$dir" == /* ]] || refuse_log_dir 'unsafe directory'
        for dir in "$HOME" "$HOME/Library" "$HOME/Library/Logs" "$HOME/Library/Logs/WinMac" "$HOME/Library/Logs/WinMac/Beta"; do
            case "$dir" in
                "$HOME/Library/Logs"|"$HOME/Library/Logs/WinMac"|"$HOME/Library/Logs/WinMac/Beta")
                    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
                        /bin/mkdir -m 700 "$dir" || [[ -d "$dir" ]] || refuse_log_dir 'could not create directory'
                    fi ;;
            esac
            [[ -d "$dir" && ! -L "$dir" && -O "$dir" ]] || refuse_log_dir 'unsafe directory'
            perms="$(/usr/bin/stat -f %Lp "$dir")" || refuse_log_dir 'cannot read directory mode'
            (( (8#$perms & 8#022) == 0 )) || refuse_log_dir 'unsafe directory permissions'
            case "$dir" in
                "$HOME/Library/Logs/WinMac"|"$HOME/Library/Logs/WinMac/Beta")
                    [[ "$perms" == 700 ]] || refuse_log_dir 'directory is not owner-only (0700 required)'
                    /bin/ls -lde "$dir" | /usr/bin/awk 'END { exit (NR != 1) }' || refuse_log_dir 'unexpected ACL' ;;
            esac
        done
        printf '%s\n' "$dir"
    )
    log_root="$(ensure_diagnostic_log_root)" || exit 1
    # The wrapper owns a private diagnostic lock and persistent pending record.
    # No run directory, desktop probe, settings write or Wine before acquiring it.
    IFS= read -r -d '' diagnostic_wrapper <<'PY' || :
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import stat
import subprocess
import sys
import tempfile
import time

root, profile, supervisor, desktop, graceful_quit_data, capture_seconds = sys.argv[1:7]
command = sys.argv[7:]
STATE = ".diagnostic-state"

def record(fd, dirfd, status, session, code=None, reason=None):
    entry = json.dumps(dict(state=status, session=str(session), code=code, reason=reason), separators=(",", ":")).encode() + b"\n"
    while entry:
        n = os.write(fd, entry)
        if not n:
            raise OSError("could not write diagnostic state")
        entry = entry[n:]
    os.fsync(fd)
    os.fsync(dirfd)

def previous(fd):
    length = os.lseek(fd, 0, os.SEEK_END)
    if not length:
        return None
    os.lseek(fd, max(0, length - 8192), os.SEEK_SET)
    tail = os.read(fd, 8192)
    if not tail.endswith(b"\n"):
        raise ValueError("partial diagnostic state record")
    value = json.loads(tail.splitlines()[-1])
    if not isinstance(value, dict) or value.get("state") not in ("pending", "clear", "blocked"):
        raise ValueError("invalid diagnostic state record")
    return value

def verified_footer(path, status):
    if not 0 <= status < 256 or status == 125:
        return None
    # Only the helper appends this once it has checked the owned process group.
    # No footer means the wrapper cannot safely permit another diagnostic.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as log:
        size = log.seek(0, os.SEEK_END)
        log.seek(max(0, size - 2048))
        tail = log.read()
        if not tail.endswith(b"\n"):
            return None  # A partial or interrupted footer cannot unlock the gate.
        valid = re.fullmatch(
            rb"\[supervisor\] finished reason=([a-z0-9-]+) status=" + str(status).encode()
            + rb" child_status=-?[0-9]+ observed_3d_windows=[0-9]+ seen_3d=[01]",
            tail.rsplit(b"\n", 2)[-2],
        )
        if not valid:
            return None
        os.fsync(log.fileno())
        return valid.group(1).decode("ascii")

def launch():
    os.umask(0o077)
    dirfd = os.open(root, os.O_DIRECTORY | os.O_NOFOLLOW)
    lock = os.open(STATE, os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK,
                   0o600, dir_fd=dirfd)
    info = os.fstat(lock)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1 or info.st_mode & 0o077:
        raise OSError("diagnostic state is not a private regular file")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("WinMac Beta diagnostic: another run is already active.", file=sys.stderr)
        return 75
    prior = previous(lock)
    if prior and prior["state"] != "clear":
        reason = prior.get("reason") or "previous diagnostic not finalized"
        print(f'WinMac Beta diagnostic blocked ({reason}); inspect the previous run and state before trying again: {prior.get("session")}; {root}/{STATE}',
              file=sys.stderr)
        return 125

    process = None
    received = 0

    def interrupt(signum, _frame):
        nonlocal received
        if received:
            return
        received = signum
        if process is not None:
            process.send_signal(signum)

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupt)

    # These probes run in the context that would open Wine.
    check = subprocess.run(["/bin/sh", desktop])
    if received:
        return 128 + received
    if check.returncode:
        return check.returncode if check.returncode >= 0 else 128 - check.returncode

    stamp = time.strftime("%Y%m%d-%H%M%SZ", time.gmtime())
    session = Path(tempfile.mkdtemp(prefix=f"{profile}-{stamp}.", dir=root))
    log_path = session / "session.log"
    # Persist the run's location even if the helper cannot initialize.
    runfd = os.open(session, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        logfd = os.open("session.log", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                        0o600, dir_fd=runfd)
        os.close(logfd)
        os.fsync(runfd)
    finally:
        os.close(runfd)
    print(f"Log: {log_path}", flush=True)
    record(lock, dirfd, "pending", log_path)
    if received:
        record(lock, dirfd, "clear", log_path, 128 + received)
        return 128 + received
    # Inherit the held lock so that even abrupt wrapper death cannot release
    # it early. The helper closes unrelated descriptors in its Wine child.
    # Only the sealed WavePair lane provides an already-verified copy path.
    quit_args = ["--graceful-quit-data", graceful_quit_data] if graceful_quit_data else []
    if capture_seconds:
        quit_args += ["--run-seconds", capture_seconds]
    process = subprocess.Popen([sys.executable, "-I", "-S", supervisor, "--log", str(log_path),
                                *quit_args, "--", *command], pass_fds=(lock,))
    if received:
        process.send_signal(received)
    status = process.wait()
    footer = verified_footer(log_path, status)
    # Only known clean completion, early idle exit or explicit cancellation
    # can clear the gate. A valid footer proves cleanup, not a safe outcome.
    cancelled = (status in (129, 130, 143) and status == 128 + received
                 and footer == f"received-signal-{received}")
    if footer and (status in (0, 65) or cancelled):
        record(lock, dirfd, "clear", log_path, status, footer)
        return status
    if footer and status in (70, 124):
        reason, result = f"{footer} (status {status})", status
    elif footer:
        reason, result = f"unexpected supervisor status {status} ({footer})", 125
    else:
        reason, result = f"cleanup not verified (status {status})", 125
    record(lock, dirfd, "blocked", log_path, status, reason)
    print(f"WinMac Beta diagnostic blocked: {reason}; inspect {log_path}.", file=sys.stderr)
    return result

try:
    sys.exit(launch())
except (OSError, ValueError) as exc:
    print(f"WinMac Beta diagnostic stopped: {exc}; inspect {root}/{STATE} before retrying.", file=sys.stderr)
    sys.exit(125)
PY
    exec /usr/bin/python3 -I -S -c "$diagnostic_wrapper" "$log_root" "$profile" "$supervisor" "$desktop" "$wave_data" "$capture_seconds" /usr/bin/env -i "${env_args[@]}" tools/macos/repro-native.sh "$game"
fi
if [[ "$normal_no_larp" == 1 ]]; then
    verify_normal_metadata ||
        { echo 'Series X No LARP refused: replacement metadata changed.' >&2; exit 69; }
    # Existing installed runtime, normal saves, no diagnostic session or log file.
    exec /usr/bin/env -i "${env_args[@]}" tools/macos/repro-native.sh "$game"
fi
# Preserve the ordinary launcher and its log path.
log="/tmp/masquerade-beta-larp-${mode}.log"
printf 'Log: %s\n' "$log"
/usr/bin/env -i "${env_args[@]}" tools/macos/repro-native.sh "$game" 2>&1 | /usr/bin/tee "$log"
