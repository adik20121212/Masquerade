#!/bin/sh
# Read the separately approved private Wave32 cohort; do not create receipts,
# copy saves or launch Wine. Both arms use exactly the same runtime artifacts.
set -eu
cd "$(dirname "$0")/../.."
root="$PWD"
bundle="$root/Beta/.larp-wave-pair-v1"
receipt="$bundle/SHA256"
pe="$bundle/winmac.exe"
stage="$root/target/metal-beta-larp-wave-pair-v1"
refuse() { printf 'LARP wave-pair refused: %s\n' "$1" >&2; exit 69; }
private_dir() {
    [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] &&
        [ "$(/usr/bin/stat -f %Lp "$1")" = 700 ]
}
sealed_file() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] && [ -r "$1" ] &&
        [ "$(/usr/bin/stat -f %Lp "$1")" = 400 ]
}
private_leaf() {
    sealed_file "$1" && [ "$(/usr/bin/stat -f %l "$1")" = 1 ] &&
        /bin/ls -lde "$1" | /usr/bin/awk 'END {exit (NR != 1)}'
}
owner_dir() {
    [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] && mode=$(/usr/bin/stat -f %Lp "$1") &&
        [ "$((0$mode & 022))" = 0 ] &&
        /bin/ls -lde "$1" | /usr/bin/awk 'END {exit (NR != 1)}'
}
valid_hash() {
    case "$1" in *[!0123456789abcdef]*) return 1 ;; esac
    [ "${#1}" = 64 ]
}
path_in_wine() { printf 'Z:%s' "$(printf '%s' "$1" | /usr/bin/tr '/' '\\')"; }
case "${1:-}" in --pins|--verify) ;; *) refuse 'invalid verifier mode' ;; esac
positions_cap=256
rays=1
metal_rt=only
expect_fg=1
case "${2:-}" in
    A|B) arm="$2"; copy_arm="$arm" ;;
    S) arm=S; copy_arm=A; receipt="$bundle/SMOKE-SHA256" ;;
    R)
        arm=R
        bundle="$root/Beta/.resolve34-ab-v1"
        receipt="$bundle/SHA256"
        pe="$bundle/winmac.exe"
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse '34fb A/B requires one toggle'; clean="$3" ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; clean="${WINMAC_BETA_RESOLVE34_CLEAN:-}" ;;
        esac
        case "$clean" in
            0) copy_arm=A ;;
            1) copy_arm=B ;;
            *) refuse 'invalid 34fb variant' ;;
        esac ;;
    P)
        arm=P
        bundle="$root/Beta/.resolve34-ab-v1"
        receipt="$bundle/RT-POSITIONS-SHA256"
        pe="$bundle/winmac.exe"
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse 'RT positions A/B requires one cap'; positions_cap="$3" ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; positions_cap="${WINMAC_METAL_RT_POSITIONS_MB:-}" ;;
        esac
        case "$positions_cap" in
            256) copy_arm=A ;;
            0) copy_arm=B ;;
            *) refuse 'invalid RT positions cap' ;;
        esac ;;
    K)
        arm=K
        bundle="$root/Beta/.shadow922e-ab-v1"
        receipt="$bundle/SHA256"
        pe="$bundle/winmac.exe"
        stage="$root/target/metal-beta-shadow922e-ab-v1"
        positions_cap=0
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse '922e A/B requires one toggle'; shadow="$3" ;;
            --verify)
                [ "$#" = 2 ] && [ -z "${WINMAC_BETA_922E_SEALED_ARM+x}" ] ||
                    refuse '922e seal must not precede verification'
                if [ -z "${WINMAC_BETA_922E_WAVEPACK+x}${WINMAC_BETA_922E_WAVEPACK_DXIL+x}" ]; then
                    shadow=0
                elif [ "${WINMAC_BETA_922E_WAVEPACK:-}" = 1 ]; then
                    shadow=1
                else
                    refuse 'invalid 922e activation'
                fi ;;
        esac
        case "$shadow" in
            0) copy_arm=A ;;
            1) copy_arm=B ;;
            *) refuse 'invalid 922e variant' ;;
        esac ;;
    D)
        arm=D
        bundle="$root/Beta/.shadow922e-ab-v1"
        receipt="$bundle/RT-DECODE-SCOPE-SHA256"
        pe="$bundle/winmac.exe"
        stage="$root/target/metal-beta-shadow922e-ab-v1"
        positions_cap=0
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse 'RT decode A/B requires one toggle'; scope="$3" ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; scope="${WINMAC_METAL_RT_DECODE_SCOPE:-}" ;;
        esac
        case "$scope" in
            0) copy_arm=A ;;
            1) copy_arm=B ;;
            *) refuse 'invalid RT decode scope variant' ;;
        esac ;;
    Y)
        arm=Y
        bundle="$root/Beta/.shadow922e-ab-v1"
        receipt="$bundle/RAYS-MODE-AB-SHA256"
        pe="$bundle/winmac.exe"
        stage="$root/target/metal-beta-shadow922e-ab-v1"
        positions_cap=0
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse 'RAYS A/B requires one mode'; rays="$3" ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; rays="${RAYS:-}" ;;
        esac
        case "$rays" in
            1) copy_arm=A ;;
            0) copy_arm=B; metal_rt= ;;
            *) refuse 'invalid RAYS mode' ;;
        esac ;;
    N)
        arm=N
        bundle="$root/Beta/.shadow922e-ab-v1"
        receipt="$bundle/SUBRENDER-AB-SHA256"
        pe="$bundle/winmac.exe"
        stage="$root/target/metal-beta-shadow922e-ab-v1"
        positions_cap=0
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse 'title scheduler A/B requires one count'; workers="$3" ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; workers="${WINMAC_SUBRENDER_WORKERS:-}" ;;
        esac
        case "$workers" in
            8) copy_arm=A ;;
            5) copy_arm=B ;;
            *) refuse 'invalid title scheduler count' ;;
        esac ;;
    E)
        arm=E
        bundle="$root/Beta/.shadow922e-ab-v1"
        receipt="$bundle/D16-CLEAR-AB-SHA256"
        pe="$bundle/winmac.exe"
        stage="$root/target/metal-beta-d16-clear-ab-v1"
        positions_cap=0
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse 'D16 clear A/B requires one toggle'; elide="$3" ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; elide="${WINMAC_METAL_D16_CLEAR_ELIDE:-}" ;;
        esac
        case "$elide" in
            0) copy_arm=A ;;
            1) copy_arm=B ;;
            *) refuse 'invalid D16 clear toggle' ;;
        esac ;;
    F)
        arm=F
        bundle="$root/Beta/.shadow922e-ab-v1"
        receipt="$bundle/X2-PACING-AB-SHA256"
        pe="$bundle/winmac.exe"
        stage="$root/target/metal-beta-x2-pacing-ab-v1"
        positions_cap=0
        case "$1" in
            --pins) [ "$#" = 3 ] || refuse 'X2 pacing A/B requires one mode'; x2_pacing="$3" ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; x2_pacing="${WINMAC_FG_X2_PACE_EXPERIMENT:-}" ;;
        esac
        case "$x2_pacing" in
            baseline) copy_arm=A ;;
            120hz) copy_arm=B ;;
            *) refuse 'invalid X2 pacing mode' ;;
        esac ;;
    G)
        arm=G
        bundle="$root/Beta/.shadow922e-ab-v1"
        receipt="$bundle/FG-REAL-COST-AB-SHA256"
        pe="$bundle/winmac.exe"
        stage="$root/target/metal-beta-shadow922e-ab-v1"
        positions_cap=0
        case "$1" in
            --pins)
                [ "$#" = 3 ] || refuse 'FG cost A/B requires one mode'
                case "$3" in on) expect_fg=1 ;; off) expect_fg=0 ;; *) refuse 'invalid FG cost mode' ;; esac ;;
            --verify) [ "$#" = 2 ] || refuse 'unexpected verifier argument'; expect_fg="${WINMAC_METALFX_FG:-}" ;;
        esac
        case "$expect_fg" in
            1) copy_arm=A ;;
            0) copy_arm=B ;;
            *) refuse 'invalid FG cost mode' ;;
        esac ;;
    *) refuse 'invalid arm' ;;
esac
for dir in "$bundle" "$stage" "$stage/x86_64-unix" "$stage/x86_64-windows"; do
    private_dir "$dir" || refuse 'missing or unsafe private runtime directory'
done
for file in "$receipt" "$pe" "$stage/x86_64-unix/winmac_metal.so" "$stage/x86_64-windows/winmac_metal.dll"; do
    sealed_file "$file" || refuse 'missing approved receipt or read-only artifact'
done
# K: version PE SO DLL CONVERTER PAIR CHECKPOINT DXIL; existing wave receipts stay unchanged.
if [ "$arm" = K ]; then
    IFS=' ' read -r version pe_sha so_sha dll_sha converter_sha pair_name checkpoint payload_sha extra < "$receipt" ||
        refuse 'unreadable approval receipt'
    stock_sha=
    [ "$version" = WINMAC-SHADOW922E-AB-V1 ] && [ -z "$extra" ] &&
    [ "$payload_sha" = 44af6ba253b5ad59158da88085b58a00115448ce05f7427ed75fba8321355668 ] ||
        refuse 'incorrect 922e receipt version or candidate pin'
elif [ "$arm" = E ]; then
    IFS=' ' read -r version pe_sha so_sha dll_sha converter_sha pair_name checkpoint extra < "$receipt" ||
        refuse 'unreadable D16 clear A/B receipt'
    stock_sha=
    [ "$version" = WINMAC-D16-CLEAR-AB-V1 ] && [ -z "$extra" ] &&
    [ "$pe_sha" = 6e79f4dabf07143ccda6494bfd6659370a3dec38ca52015cd348598897d47e8c ] &&
    [ "$so_sha" = f3ee5018ab413212e6932c7a40c9cafec4f0929db9c83b42355c44c871798332 ] &&
    [ "$dll_sha" = fdb713b9ae19a6f57eab0cc8d06794645e82ea7164d27a70d7051f61e173569e ] ||
        refuse 'D16 clear must keep the combined PE and use an approved new native bridge'
    for prior in "$bundle/SHA256" "$bundle/RT-DECODE-SCOPE-SHA256" \
                 "$bundle/RAYS-MODE-AB-SHA256" "$bundle/SUBRENDER-AB-SHA256"; do
        if [ -e "$prior" ] || [ -L "$prior" ]; then
            private_leaf "$prior" &&
            IFS=' ' read -r old_version old_pe old_so old_dll old_conv old_pair old_checkpoint old_extra < "$prior" &&
            valid_hash "$old_checkpoint" && [ "$old_pe:$old_conv" = "$pe_sha:$converter_sha" ] &&
            [ "$old_pair" != "$pair_name" ] ||
                refuse 'D16 clear needs the same PE+converter and a different checkpoint pair'
        fi
    done
elif [ "$arm" = F ]; then
    IFS=' ' read -r version pe_sha so_sha dll_sha converter_sha pair_name checkpoint extra < "$receipt" ||
        refuse 'unreadable X2 pacing A/B receipt'
    stock_sha=
    [ "$version" = WINMAC-X2-PACING-AB-V1 ] && [ -z "$extra" ] &&
    [ "$pe_sha" = 6e79f4dabf07143ccda6494bfd6659370a3dec38ca52015cd348598897d47e8c ] &&
    [ "$so_sha" = 21577eae2add725bab7535c2ecd42da404ed65aa153a2c0d5f44be889621ef4b ] && [ "$dll_sha" = d5240f3909721d770ff3ce402beaa3906760ea0f5632ed05164f51fb9994f822 ] ||
        refuse 'X2 pacing must keep the combined PE and exact approved instrumented native bridge'
    for prior in "$bundle/SHA256" "$bundle/RT-DECODE-SCOPE-SHA256" "$bundle/RAYS-MODE-AB-SHA256" \
                 "$bundle/SUBRENDER-AB-SHA256" "$bundle/D16-CLEAR-AB-SHA256"; do
        if [ -e "$prior" ] || [ -L "$prior" ]; then
            private_leaf "$prior" &&
            IFS=' ' read -r old_version old_pe old_so old_dll old_conv old_pair old_checkpoint old_extra < "$prior" &&
            valid_hash "$old_checkpoint" && [ "$old_pe:$old_conv" = "$pe_sha:$converter_sha" ] &&
            [ "$old_pair" != "$pair_name" ] ||
                refuse 'X2 pacing needs the same PE+converter and a fresh different checkpoint pair'
        fi
    done
    display_probe="$root/tools/macos/x2-pacing-display.py"
    owner_dir "$root/tools" && owner_dir "$root/tools/macos" &&
    [ -f "$display_probe" ] && [ ! -L "$display_probe" ] && [ -O "$display_probe" ] && [ -r "$display_probe" ] &&
    [ "$(/usr/bin/stat -f '%Lp:%l' "$display_probe")" = 644:1 ] &&
    /bin/ls -lde "$display_probe" | /usr/bin/awk 'END {exit (NR != 1)}' ||
        refuse 'X2 pacing display-preflight helper missing or unsafe'
    /usr/bin/python3 -I -S "$display_probe" >/dev/null || refuse 'X2 pacing requires sole active built-in nominal 120Hz display'
elif [ "$arm" = G ]; then
    IFS=' ' read -r version pe_sha so_sha dll_sha converter_sha pair_name checkpoint extra < "$receipt" ||
        refuse 'unreadable FG cost A/B receipt'
    stock_sha=
    [ "$version" = WINMAC-FG-REAL-COST-AB-V1 ] && [ -z "$extra" ] &&
    [ "$pe_sha" = 6e79f4dabf07143ccda6494bfd6659370a3dec38ca52015cd348598897d47e8c ] &&
    [ "$so_sha" = c8199e2699b3acdbbcfab580a1e9c5481bc8c338d2c92ec05a37bc6d291503cf ] &&
    [ "$dll_sha" = 27bc8d96800eca998a8c8cec4c8326de077ea0635fe514c7f7692b6927c676c3 ] &&
    [ "$checkpoint" = e559b393f301f2ac8c5af8115ec515334aa946e0f7bb7746cdd0e8c831a83086 ] ||
        refuse 'FG cost must keep the original combined runtime and exact neutral private settings manifest'
    for prior in "$bundle/SHA256" "$bundle/RT-DECODE-SCOPE-SHA256" "$bundle/RAYS-MODE-AB-SHA256" \
                 "$bundle/SUBRENDER-AB-SHA256" "$bundle/D16-CLEAR-AB-SHA256" "$bundle/X2-PACING-AB-SHA256"; do
        if [ -e "$prior" ] || [ -L "$prior" ]; then
            private_leaf "$prior" &&
            IFS=' ' read -r old_version old_pe old_so old_dll old_conv old_pair old_checkpoint old_extra < "$prior" &&
            valid_hash "$old_checkpoint" && [ "$old_pe:$old_conv" = "$pe_sha:$converter_sha" ] &&
            [ "$old_pair" != "$pair_name" ] ||
                refuse 'FG cost needs the same PE+converter and a fresh different checkpoint pair'
        fi
    done
elif [ "$arm" = D ] || [ "$arm" = Y ] || [ "$arm" = N ]; then
    IFS=' ' read -r version pe_sha so_sha dll_sha converter_sha pair_name checkpoint extra < "$receipt" ||
        refuse 'unreadable combined runtime A/B receipt'
    stock_sha=
    want_version=WINMAC-RT-DECODE-SCOPE-AB-V1
    [ "$arm" != Y ] || want_version=WINMAC-RAYS-MODE-AB-V1
    [ "$arm" != N ] || want_version=WINMAC-SUBRENDER-AB-V1
    [ "$version" = "$want_version" ] && [ -z "$extra" ] ||
        refuse 'incorrect combined runtime receipt version or fields'
    prior="$bundle/SHA256"
    if [ -e "$prior" ] || [ -L "$prior" ]; then
        private_leaf "$prior" &&
        IFS=' ' read -r k_version k_pe k_so k_dll k_conv k_pair k_checkpoint k_dxil k_extra < "$prior" &&
        [ "$k_version" = WINMAC-SHADOW922E-AB-V1 ] && [ -z "$k_extra" ] &&
        valid_hash "$k_checkpoint" && valid_hash "$k_dxil" &&
        [ "$k_pe:$k_so:$k_dll:$k_conv" = "$pe_sha:$so_sha:$dll_sha:$converter_sha" ] ||
            refuse 'RT decode and 922e must use the same runtime'
        [ "$k_pair" != "$pair_name" ] || refuse 'combined A/B requires a different checkpoint pair from 922e'
    fi
    if [ "$arm" = Y ] || [ "$arm" = N ]; then
        prior="$bundle/RT-DECODE-SCOPE-SHA256"
        if [ -e "$prior" ] || [ -L "$prior" ]; then
            private_leaf "$prior" &&
            IFS=' ' read -r d_version d_pe d_so d_dll d_conv d_pair d_checkpoint d_extra < "$prior" &&
            [ "$d_version" = WINMAC-RT-DECODE-SCOPE-AB-V1 ] && [ -z "$d_extra" ] &&
            valid_hash "$d_checkpoint" &&
            [ "$d_pe:$d_so:$d_dll:$d_conv" = "$pe_sha:$so_sha:$dll_sha:$converter_sha" ] &&
            [ "$d_pair" != "$pair_name" ] ||
                refuse 'this A/B requires the same RT scope runtime and a different checkpoint pair'
        fi
    fi
    if [ "$arm" = N ]; then
        prior="$bundle/RAYS-MODE-AB-SHA256"
        if [ -e "$prior" ] || [ -L "$prior" ]; then
            private_leaf "$prior" &&
            IFS=' ' read -r y_version y_pe y_so y_dll y_conv y_pair y_checkpoint y_extra < "$prior" &&
            [ "$y_version" = WINMAC-RAYS-MODE-AB-V1 ] && [ -z "$y_extra" ] &&
            valid_hash "$y_checkpoint" &&
            [ "$y_pe:$y_so:$y_dll:$y_conv" = "$pe_sha:$so_sha:$dll_sha:$converter_sha" ] &&
            [ "$y_pair" != "$pair_name" ] ||
                refuse 'title scheduler requires the same RAYS runtime and a different checkpoint pair'
        fi
    fi
else
    IFS=' ' read -r version pe_sha so_sha dll_sha pair_name checkpoint stock_sha extra < "$receipt" ||
        refuse 'unreadable approval receipt'
fi
if [ "$arm" = K ] || [ "$arm" = D ] || [ "$arm" = Y ] || [ "$arm" = N ] || [ "$arm" = E ] || [ "$arm" = F ] || [ "$arm" = G ]; then
    case "$pair_name" in pair-mqcsmhmr|pair-o1sppumw) refuse 'combined runtime A/B requires a fresh separate checkpoint' ;; esac
    for prior in "$root/Beta/.larp-wave-pair-v1/SHA256" "$root/Beta/.larp-wave-pair-v1/SMOKE-SHA256"                  "$root/Beta/.resolve34-ab-v1/SHA256" "$root/Beta/.resolve34-ab-v1/RT-POSITIONS-SHA256"; do
        if [ -e "$prior" ] || [ -L "$prior" ]; then
            sealed_file "$prior" &&
            IFS=' ' read -r p_version p_pe p_so p_dll p_pair p_checkpoint p_other < "$prior" &&
            [ "$p_pair" != "$pair_name" ] || refuse '922e A/B must not share a prior checkpoint pair'
        fi
    done
    [ "$(pwd -P)" = "$root" ] || refuse '922e checkout path is not canonical'
    for parent in "$root/Beta" "$root/target" "$bundle" "$stage" "$stage/x86_64-unix" "$stage/x86_64-windows"; do
        owner_dir "$parent" || refuse '922e runtime directory is indirect or writable by others'
    done
    for input in "$receipt" "$pe" "$stage/x86_64-unix/winmac_metal.so" "$stage/x86_64-windows/winmac_metal.dll"; do
        private_leaf "$input" || refuse '922e sealed runtime input is linked or has an ACL'
    done
    # Use the actual framework version A path, not its facade or Versions/Current symlinks.
    wine_root="$root/target/wine-cx"
    fw="$wine_root/lib/external/D3DMetal.framework"
    converter="$fw/Versions/A/Resources/libmetalirconverter.dylib"
    for parent in "$wine_root" "$wine_root/lib" "$wine_root/lib/external" "$fw"                   "$fw/Versions" "$fw/Versions/A" "$fw/Versions/A/Resources"; do
        owner_dir "$parent" || refuse '922e converter framework path changed'
    done
    [ -f "$converter" ] && [ ! -L "$converter" ] && [ -O "$converter" ] && [ -r "$converter" ] &&
        [ "$(/usr/bin/stat -f '%Lp:%l' "$converter")" = 755:1 ] &&
        /bin/ls -lde "$converter" | /usr/bin/awk 'END {exit (NR != 1)}' ||
        refuse '922e converter final file is unsafe'
    [ "$converter_sha" = 1793762142986252eaefe154f333542e3577155a5c156456322ebf220072f203 ] ||
        refuse 'combined runtime converter pin changed'
    actual=$(/usr/bin/shasum -a 256 "$converter") || refuse 'could not read converter'
    [ "${actual%% *}" = "$converter_sha" ] || refuse 'converter bytes changed'
    if [ "$arm" = K ] && [ "$shadow" = 1 ]; then
        payload="$bundle/922e-wavepack.dxil"
        private_leaf "$payload" && [ "$(/usr/bin/stat -f %z "$payload")" = 340680 ] ||
            refuse '922e candidate must be a sealed, unlinked 340680-byte file'
        actual=$(/usr/bin/shasum -a 256 "$payload") || refuse 'could not read 922e candidate'
        [ "${actual%% *}" = "$payload_sha" ] || refuse '922e candidate bytes changed'
    fi
    if [ "$1" = --verify ]; then
        [ "${WINMAC_MSC_LIB:-}" = "$converter" ] || refuse 'combined runtime converter selection changed'
        if [ "$arm" = K ]; then
            [ -z "${WINMAC_METAL_RT_DECODE_SCOPE+x}" ] || refuse '922e A/B excludes RT decode scope'
            if [ "$shadow" = 1 ]; then
                [ "${WINMAC_BETA_922E_WAVEPACK_DXIL:-}" = "$(path_in_wine "$payload")" ] ||
                    refuse '922e B candidate selection changed'
            fi
        else
            [ -z "${WINMAC_BETA_922E_WAVEPACK+x}${WINMAC_BETA_922E_WAVEPACK_DXIL+x}${WINMAC_BETA_922E_SEALED_ARM+x}" ] ||
                refuse 'this A/B excludes 922e'
            [ "${WINMAC_METAL_SERIAL_COMPUTE:-}" = direct ] ||
                refuse 'this A/B requires existing direct compute mode'
        fi
    fi
elif [ "$arm" = R ] || [ "$arm" = P ]; then
    expected_version=WINMAC-RESOLVE34-AB-V1
    [ "$arm" != P ] || expected_version=WINMAC-RT-POSITIONS-AB-V1
    [ "$version" = "$expected_version" ] && [ -z "$stock_sha$extra" ] ||
        refuse 'incorrect no-LARP A/B receipt version or fields'
    if [ "$arm" = P ]; then
        prior="$bundle/SHA256"
        sealed_file "$prior" &&
        IFS=' ' read -r r_version r_pe r_so r_dll r_pair r_checkpoint r_extra < "$prior" &&
        [ "$r_version" = WINMAC-RESOLVE34-AB-V1 ] && [ -z "$r_extra" ] &&
        valid_hash "$r_checkpoint" &&
        [ "$r_pe:$r_so:$r_dll" = "$pe_sha:$so_sha:$dll_sha" ] ||
            refuse 'RT positions A/B must use the same exact 34fb runtime'
        [ "$r_pair" != "$pair_name" ] || refuse 'RT positions A/B requires a different checkpoint pair'
    fi
    case "$pair_name" in
        pair-mqcsmhmr|pair-o1sppumw) refuse '34fb A/B requires a fresh separate checkpoint' ;;
    esac
    for wave_receipt in "$root/Beta/.larp-wave-pair-v1/SHA256" "$root/Beta/.larp-wave-pair-v1/SMOKE-SHA256"; do
        if [ -e "$wave_receipt" ] || [ -L "$wave_receipt" ]; then
            sealed_file "$wave_receipt" &&
            IFS=' ' read -r wave_version wave_pe wave_so wave_dll wave_pair wave_checkpoint wave_stock wave_extra < "$wave_receipt" &&
            [ "$wave_pair" != "$pair_name" ] ||
                refuse '34fb A/B must not share a WavePair checkpoint'
        fi
    done
elif [ "$arm" = S ]; then
    [ "$version" = LARP-WAVE-PAIR-SMOKE-V1 ] && [ -z "$stock_sha$extra" ] ||
        refuse 'incorrect smoke receipt version or fields'
    case "$pair_name" in
        pair-mqcsmhmr|pair-o1sppumw) refuse 'smoke requires a fresh separate checkpoint' ;;
    esac
    # If the separate A/B receipt also exists, use the same binaries but never its saves.
    ab_receipt="$bundle/SHA256"
    if [ -e "$ab_receipt" ] || [ -L "$ab_receipt" ]; then
        sealed_file "$ab_receipt" &&
        IFS=' ' read -r ab_version ab_pe ab_so ab_dll ab_pair ab_checkpoint ab_stock ab_extra < "$ab_receipt" &&
        [ "$ab_version" = LARP-WAVE-PAIR-V1 ] && [ -z "$ab_extra" ] &&
        valid_hash "$ab_checkpoint" && valid_hash "$ab_stock" &&
        [ "$ab_pe:$ab_so:$ab_dll" = "$pe_sha:$so_sha:$dll_sha" ] &&
        [ "$ab_pair" != "$pair_name" ] || refuse 'smoke and A/B must pin the same runtime and different checkpoints'
    fi
else
    [ "$version" = LARP-WAVE-PAIR-V1 ] && [ -z "$extra" ] && valid_hash "$stock_sha" ||
        refuse 'incorrect receipt version or fields (stock manifest SHA required)'
fi
for value in "$pe_sha" "$so_sha" "$dll_sha" "$checkpoint"; do
    valid_hash "$value" || refuse 'invalid SHA-256 in approval receipt'
done
printf '%s\n' "$pair_name" | /usr/bin/grep -Eq '^pair-[a-z0-9_]{8}$' ||
    refuse 'invalid checkpoint pair name'
for pin in "$pe:$pe_sha" "$stage/x86_64-unix/winmac_metal.so:$so_sha" "$stage/x86_64-windows/winmac_metal.dll:$dll_sha"; do
    live=$(/usr/bin/shasum -a 256 "${pin%:*}") || refuse 'could not check a runtime artifact'
    [ "${live%% *}" = "${pin##*:}" ] || refuse 'approved runtime artifact changed'
done
pair="$HOME/Library/Application Support/WinMac Beta Diagnostics/$pair_name"
for dir in "$pair" "$pair/A" "$pair/B"; do
    private_dir "$dir" || refuse 'missing or unsafe private checkpoint'
done
[ ! "$pair/A" -ef "$pair/B" ] || refuse 'A/B checkpoints must be independent'
data="$pair/$copy_arm"
if [ "$arm" = Y ] || [ "$arm" = N ] || [ "$arm" = E ] || [ "$arm" = F ] || [ "$arm" = G ]; then
    cache_name=rays-cache
    [ "$arm" != N ] || cache_name=scheduler-cache
    [ "$arm" != E ] || cache_name=d16-clear-cache
    [ "$arm" != F ] || cache_name=x2-pacing-cache
    [ "$arm" != G ] || cache_name=fg-cost-cache
    cache="$data/$cache_name"
    for held in "$pair/A/$cache_name" "$pair/B/$cache_name"; do
        private_dir "$held" && owner_dir "$held" || refuse 'A/B requires private cache copies'
    done
    [ ! "$pair/A/$cache_name" -ef "$pair/B/$cache_name" ] || refuse 'A/B cache copies must be independent'
    bad=$(/usr/bin/find "$cache" \( ! -user "$(/usr/bin/id -un)" -o \
        \( ! -type d \( ! -type f -o -links +1 \) \) \) -print -quit) || refuse 'could not inspect RAYS cache copy'
    [ -z "$bad" ] || refuse 'RAYS cache holds links or non-regular inputs'
    if [ "$1" = --verify ]; then
        [ "${WINMAC_CACHE_DIR:-}" = "$(path_in_wine "$cache")" ] &&
        [ "${WINMAC_METAL_NO_CACHE:-}" = 1 ] &&
        [ -z "${WINMAC_METAL_CACHE+x}${WINMAC_BVH_BUILDER+x}${WINMAC_STRUCTURE_VIEWS+x}${WINMAC_METAL_RT_DECODE_SCOPE+x}" ] ||
            refuse 'RAYS cache or alternate treatment changed'
        if [ "$arm" = E ] || [ "$arm" = F ] || [ "$arm" = G ]; then
            [ "${WINMAC_SUBRENDER_WORKERS:-}" = 8 ] &&
            [ -z "${WINMAC_METAL_GPU_TIMES+x}${WINMAC_SHADOW_FENCE_PROBE+x}" ] ||
                refuse 'this A/B requires workers=8 and native encoder profilers off'
        fi
        if [ "$arm" = F ]; then
            [ -z "${WINMAC_METAL_D16_CLEAR_ELIDE+x}" ] || refuse 'X2 pacing excludes D16 clear elision'
        fi
        if [ "$arm" = G ]; then
            [ "${WINMAC_SETTINGS_MENU:-}" = 1 ] &&
            [ -z "${WINMAC_FG_X2_PACE_EXPERIMENT+x}${WINMAC_METAL_D16_CLEAR_ELIDE+x}" ] ||
                refuse 'FG cost requires neutral settings handling and no pacing/D16 experiment'
        fi
        if [ "$rays" = 1 ]; then
            [ "${WINMAC_AMBIENT+x}${WINMAC_ALPHA_LIGHT+x}" = xx ] &&
            [ -z "$WINMAC_AMBIENT$WINMAC_ALPHA_LIGHT" ] && [ "${WINMAC_RAY_SKIP:-}" = 0 ] &&
            [ "${WINMAC_METAL_RT_FREE:-}:${WINMAC_METAL_RT_REFIT:-}:${WINMAC_METAL_RT_COPY:-}:${WINMAC_METAL_RT_COMPACT:-}:${WINMAC_METAL_RT_ORDERED:-}" = 1:1:1:1:1 ] ||
                refuse 'RAYS=1 default bundle changed'
        else
            [ -z "${WINMAC_METAL_RT+x}${WINMAC_METAL_RT_FREE+x}${WINMAC_METAL_RT_REFIT+x}${WINMAC_METAL_RT_COPY+x}${WINMAC_METAL_RT_COMPACT+x}${WINMAC_METAL_RT_ORDERED+x}" ] &&
            [ "${WINMAC_AMBIENT:-}" = estimate ] && [ "${WINMAC_ALPHA_LIGHT:-}" = 0 ] &&
            [ "${WINMAC_RAY_SKIP:-}" = activate,shadow ] || refuse 'RAYS=0 lighting fallback changed'
        fi
    fi
fi
checker="$root/Beta/prepare-ab-data.sh"
[ -f "$checker" ] && [ ! -L "$checker" ] && [ -O "$checker" ] && [ -r "$checker" ] ||
    refuse 'missing checkpoint verifier'
/bin/sh "$checker" --verify-arm "$data" "$checkpoint" >/dev/null || refuse 'selected checkpoint is not pristine'
if [ "$arm" = G ]; then
    # Bound to selected private data, not the Wine prefix. Require precisely
    # one occurrence: the settings parser accepts last recognized key wins.
    /usr/bin/awk '
      /^[[:space:]]*frame_generation[[:space:]]*=/ {
        n++; if ($0 ~ /^[[:space:]]*frame_generation[[:space:]]*=[[:space:]]*default[[:space:]]*$/) good++
      } END { exit !(n == 1 && good == 1) }
    ' "$data/7952987A/settings.ini" || refuse 'FG cost requires exactly one private frame_generation=default'
fi
if [ "$arm" = S ] || [ "$arm" = R ] || [ "$arm" = P ] || [ "$arm" = K ] || [ "$arm" = D ] || [ "$arm" = Y ] || [ "$arm" = N ] || [ "$arm" = E ] || [ "$arm" = F ] || [ "$arm" = G ]; then
    # These diagnostics do not authorize any replacement bytes or overlay.
    { [ "$arm" != S ] || [ "$#" = 2 ]; } &&
    [ -z "${WINMAC_LARP_WAVE_PAIR_DIR:-}" ] ||
        refuse 'overlay must be absent in no-LARP diagnostics'
    pack="$root/target/shader-replace"
    [ -d "$pack" ] && [ ! -L "$pack" ] && [ -O "$pack" ] && [ -r "$pack" ] && [ -x "$pack" ] ||
        refuse 'missing or unsafe empty replacement metadata'
    metadata_entries=$(/usr/bin/find "$pack" -mindepth 1 -maxdepth 1 -print -quit) ||
        refuse 'could not inspect replacement metadata'
    [ -z "$metadata_entries" ] || refuse 'replacement metadata must be empty'
    selected=off
    if [ "$1" = --verify ]; then
        if [ "$arm" = R ] || [ "$arm" = P ] || [ "$arm" = K ] || [ "$arm" = D ] || [ "$arm" = Y ] || [ "$arm" = N ] || [ "$arm" = E ] || [ "$arm" = F ] || [ "$arm" = G ]; then
            [ -z "${WINMAC_SHADER_CLEAN+x}" ] || refuse 'no-LARP A/B excludes global shader cleanup'
        fi
        if [ "$arm" = P ] || [ "$arm" = K ] || [ "$arm" = D ] || [ "$arm" = Y ] || [ "$arm" = N ] || [ "$arm" = E ] || [ "$arm" = F ] || [ "$arm" = G ]; then
            [ "${WINMAC_BETA_RESOLVE34_CLEAN:-}" = 0 ] ||
                refuse 'this A/B requires 34fb cleanup off in both arms'
        fi
        if [ "$arm" = K ] || [ "$arm" = D ] || [ "$arm" = Y ] || [ "$arm" = N ] || [ "$arm" = E ] || [ "$arm" = F ] || [ "$arm" = G ]; then
            [ -z "${WINMAC_TEMPORAL_PSO_AB+x}" ] || refuse 'combined runtime A/B excludes the temporal PSO experiment'
        fi
        # The named copy, one-shot nonce and mailbox must come from our diagnostic supervisor.
        [ "${WINMAC_DIAG_QUIT_DATA:-}" = "$(path_in_wine "$data")" ] &&
        valid_hash "${WINMAC_DIAG_QUIT_NONCE:-}" || refuse 'smoke needs the graceful diagnostic supervisor'
        case "${WINMAC_DIAG_QUIT_DIR:-}" in Z:\\*)
            control=$(printf '%s' "${WINMAC_DIAG_QUIT_DIR#Z:}" | /usr/bin/tr '\\' '/') ;;
        *) refuse 'smoke needs a private graceful mailbox' ;;
        esac
        case "$control" in
            "$HOME/Library/Logs/WinMac/Beta/"series-x-????????-??????Z.????????/quit-control) ;;
            *) refuse 'smoke needs a private graceful mailbox' ;;
        esac
        [ "$(path_in_wine "$control")" = "$WINMAC_DIAG_QUIT_DIR" ] &&
        private_dir "$control" && private_dir "${control%/*}" ||
            refuse 'smoke graceful mailbox changed'
    fi
else
    # Both the explicit preflight and the last pre-exec check verify real bytes.
    selector="$root/Beta/larp-tracing-ids.sh"
    pack="$HOME/Downloads/Larp/bin/shader-replace"
    [ -f "$selector" ] && [ ! -L "$selector" ] && [ -O "$selector" ] && [ -r "$selector" ] ||
        refuse 'missing stock tracing selector'
    selected=$(/bin/sh "$selector" "$pack") || refuse 'stock tracing manifest failed'
    selected_sha=$(printf '%s' "$selected" | /usr/bin/shasum -a 256)
    [ "${selected_sha%% *}" = a20b7e008cdbdebd2343d72a0f01cc9e5ab7489f9bccc6ea1dd3c090d7482588 ] ||
        refuse 'approved 64-ID manifest changed'
    inputs="$root/tools/macos/larp-wave-pair.py"
    [ -f "$inputs" ] && [ ! -L "$inputs" ] && [ -O "$inputs" ] && [ -r "$inputs" ] ||
        refuse 'missing stock/overlay verifier'
    stock_now=$(/usr/bin/python3 -I -S "$inputs" --stock-sha256 --pack "$pack") ||
        refuse 'could not verify stock loader-visible bytes'
    [ "$stock_now" = "$stock_sha" ] || refuse 'approved stock loader-visible bytes changed'
    overlay=
    case "$1/$arm" in
        --pins/A) [ "$#" = 2 ] || refuse 'overlay must be absent in A' ;;
        --pins/B) [ "$#" = 3 ] || refuse 'overlay required in B'; overlay="$3" ;;
        --verify/A) [ "$#" = 2 ] && [ -z "${WINMAC_LARP_WAVE_PAIR_DIR:-}" ] ||
                        refuse 'overlay must be absent in A' ;;
        --verify/B)
            [ "$#" = 2 ] || refuse 'unexpected verifier argument'
            wine_overlay="${WINMAC_LARP_WAVE_PAIR_DIR:-}"
            case "$wine_overlay" in Z:\\*)
                overlay=$(printf '%s' "${wine_overlay#Z:}" | /usr/bin/tr '\\' '/')
                [ "$(path_in_wine "$overlay")" = "$wine_overlay" ] || refuse 'invalid B overlay path' ;;
                *) refuse 'overlay required in B' ;;
            esac ;;
    esac
    if [ "$arm" = B ]; then
        /usr/bin/python3 -I -S "$inputs" --verify-overlay "$overlay" ||
            refuse 'B overlay is incomplete, altered, or unsafe'
    fi
fi
if [ "$1" = --pins ]; then
    printf '%s %s %s %s %s\n' "$pe_sha" "$so_sha" "$dll_sha" "$pair_name" "$stock_sha"
    exit 0
fi
# Verify the same bindings after all lower-launcher environment mutations.
[ "${WINMAC_SHADER_REPLACE:-}" = "$selected" ] &&
[ "${WINMAC_SHADER_REPLACE_DIR:-}" = "$(path_in_wine "$pack")" ] &&
[ "${WINMAC_LARP_STOCK_SHA256:-}" = "$stock_sha" ] &&
[ "${WINMAC_DATA_DIR:-}" = "$(path_in_wine "$data")" ] &&
[ "${WINMAC_PREBUILT_EXE:-}" = "$pe" ] &&
[ "${WINMAC_PREBUILT_SHA256:-}" = "$pe_sha" ] &&
[ "${WINMAC_PREBUILT_BRIDGE_SO_SHA256:-}" = "$so_sha" ] &&
[ "${WINMAC_PREBUILT_BRIDGE_DLL_SHA256:-}" = "$dll_sha" ] &&
[ "${BRIDGE_DIR:-}" = "${stage##*/}" ] &&
[ "${WINMAC_METAL_DLL:-}" = "$(path_in_wine "$stage/x86_64-windows/winmac_metal.dll")" ] &&
[ "${WINEDLLPATH:-}" = "$stage" ] &&
[ "${WINMAC_GPU:-}" = metal ] && [ "${WINMAC_METAL_PROTECT_TARGETS:-}" = 1 ] &&
[ "${WINMAC_CONSOLE:-}" = series-x ] && [ "${WINMAC_OUTPUT:-}" = 1920x1080 ] &&
[ "${WINMAC_FIDELITYFX_NATIVE:-}" = 1 ] && [ "${WINMAC_FIDELITYFX_METALFX:-}" = temporal ] &&
[ "${WINMAC_METAL_RETINA:-}" = 1 ] && [ "${WINMAC_METAL_DISPLAY_SYNC:-}" = 0 ] &&
[ "${WINMAC_ASYNC_PRESENT:-}" = 1 ] && [ "${WINMAC_METALFX_FG:-}" = "$expect_fg" ] &&
[ "${WINMAC_FG_ADAPTIVE60:-}" = 0 ] && [ "${WINMAC_FG_DIRECT_GENERATED:-}" = '' ] &&
[ "${WINMAC_FG_X2_LATE_DROP:-}" = 0 ] && [ "${WINMAC_METALFX_RGB9E5_FAST:-}" = 0 ] &&
[ "${WINMAC_FG_PACING:-}" = '' ] && [ "${WINMAC_PERF_AB:-}" = 1 ] &&
[ "${WINMAC_METAL_RT:-}" = "$metal_rt" ] && [ "${WINMAC_METAL_RT_POSITIONS_MB:-}" = "$positions_cap" ] &&
[ "${RAYS:-}" = "$rays" ] || refuse 'profile, shader subset or runtime pins changed'
