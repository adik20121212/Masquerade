#!/bin/sh
# Compiles only a standalone CPU fixture, not the application or live bridge.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/winmac-partial-interop.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT HUP INT TERM
if [ -z "${RUSTC:-}" ]; then
    if command -v rustc >/dev/null 2>&1; then
        RUSTC=rustc
    else
        channel=$(sed -n 's/^channel = "\([^"]*\)"$/\1/p' "$root/rust-toolchain.toml")
        for candidate in "${RUSTUP_HOME:-$HOME/.rustup}/toolchains/$channel"-*/bin/rustc; do
            if [ -x "$candidate" ]; then RUSTC=$candidate; break; fi
        done
        : "${RUSTC:?No local rustc; set RUSTC to an installed compiler}"
    fi
fi
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -pedantic -pthread \
    -c "$here/partial-submit-integration.c" -o "$tmp/contract-fixture.o"
"${AR:-ar}" rcs "$tmp/libcontract_fixture.a" "$tmp/contract-fixture.o"
# Append a private child test module, preserving access to the actual
# test-only Rust contract without changing its visibility or application code.
{
    cat "$root/crates/winmac-gpu/src/metal/submit_contract.rs"
    printf '\n#[path = "%s/partial-submit-integration.rs"]\nmod shared_transcript_fixture;\n' "$here"
} > "$tmp/submit_contract_fixture.rs"
"$RUSTC" --edition=2024 --test "$tmp/submit_contract_fixture.rs" \
    -L "native=$tmp" -l static=contract_fixture -o "$tmp/tests"
"$tmp/tests" "$@"
