#!/bin/zsh
# Compile the standalone PE and prove its linked x64 SEH scope. No Wine, game,
# debugger or GPU process is started. The printed EXE is for a separately
# approved, isolated functional run. Only files in mktemp's directory change.
set -eu
llvm=${LLVM_BIN:-/opt/homebrew/opt/llvm/bin}
gcc=${MINGW_CC:-x86_64-w64-mingw32-gcc}
sdk=$("$gcc" -print-sysroot)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/winmac-shadow-local-seh.XXXXXXXX")
built=0
trap 'if (( ! built )); then rm -rf -- "$tmp"; fi' EXIT
compile=("$llvm/clang" --target=x86_64-w64-windows-gnu
    -isystem "$sdk/x86_64-w64-mingw32/include"
    -std=c17 -O3 -Wall -Wextra -Werror -fms-extensions -fexceptions
    "-ffile-prefix-map=$tmp=shadow-local-read")
# Keep authored C in this allowlisted shell file, as in metal-bridge.sh.
cat > "$tmp/shadow-local-read.h" <<'HEADER'
#ifndef WINMAC_SHADOW_LOCAL_READ_H
#define WINMAC_SHADOW_LOCAL_READ_H
#include <stddef.h>

/* Prototype for known typed-shadow source spans in THIS Windows process.
 * dst must be an initialized writable scratch slice, disjoint from src.
 * Only 1 means the whole scratch slice can be consumed. On 0 the scratch
 * may be partially overwritten: discard it and follow existing fallback.
 * This deliberately does not replace ReadProcessMemory elsewhere, and it
 * does not promise a snapshot or detect concurrent guest writes/remapping. */
int winmac_shadow_read_local_guarded(const void *src, void *dst, size_t len);

#endif
HEADER
cat > "$tmp/candidate.c" <<'CANDIDATE'
/* Opt-in experiment: compiled only by this script.
 * -fexceptions -fms-extensions -fno-builtin-memmove are part of the
 * contract; the linked PE must prove that the copy is in the SEH scope. */
#if !defined(_WIN32) || !defined(__x86_64__) || !defined(__clang__)
#error "The guarded shadow reader requires Windows x64 SEH using clang"
#endif

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <excpt.h>
#include <stdint.h>
#include <string.h>
#include "shadow-local-read.h"

static LONG source_fault(const EXCEPTION_POINTERS *ep, uintptr_t begin, size_t len)
{
    const EXCEPTION_RECORD *r = ep->ExceptionRecord;
    switch (r->ExceptionCode) {
        case EXCEPTION_ACCESS_VIOLATION:
        case EXCEPTION_IN_PAGE_ERROR:
        case EXCEPTION_GUARD_PAGE:
            break;
        default:
            return EXCEPTION_CONTINUE_SEARCH;
    }
    if (r->NumberParameters < 2 || r->ExceptionInformation[0] != 0)
        return EXCEPTION_CONTINUE_SEARCH; /* Not a read. */
    uintptr_t at = (uintptr_t)r->ExceptionInformation[1];
    return at - begin < len ? EXCEPTION_EXECUTE_HANDLER : EXCEPTION_CONTINUE_SEARCH;
}

__declspec(noinline) int winmac_shadow_read_local_guarded(const void *src, void *dst, size_t len)
{
    const uintptr_t s = (uintptr_t)src, d = (uintptr_t)dst;
    if (len == 0) return 1;
    if (!s || !d || len > UINTPTR_MAX - s || len > UINTPTR_MAX - d)
        return 0;
    if (s < d + len && d < s + len) return 0; /* Not our scratch slice. */
    __try {
        memmove(dst, src, len);
    } __except (source_fault(GetExceptionInformation(), s, len)) {
        return 0;
    }
    return 1;
}
CANDIDATE
cat > "$tmp/fixture.c" <<'FIXTURE'
/* Standalone CPU-only PE fixture. This file is not part of WinMac or the game. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <excpt.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "shadow-local-read.h"

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "%s:%d: %s (win32=%lu)\n", __FILE__, __LINE__, #expr, GetLastError()); \
    exit(1); \
} } while (0)

enum { PAGE_UNIT = 65536, PAGES = 3, TINY = 128, SENTINEL = 0xb3 };
typedef int (*reader)(const void *, void *, size_t);

static __declspec(noinline) int baseline(const void *src, void *dst, size_t len)
{
    SIZE_T ignored = 0;
    return ReadProcessMemory(GetCurrentProcess(), src, dst, len, &ignored) != 0;
}

static unsigned char pattern(size_t pos)
{
    return (unsigned char)((pos * 73u) ^ (pos >> 5u) ^ (pos >> 17u));
}

static unsigned char *three_pages(DWORD middle)
{
    unsigned char *src = VirtualAlloc(NULL, PAGE_UNIT * PAGES,
                                     MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    DWORD old = 0;
    CHECK(src != NULL);
    for (size_t i = 0; i < PAGE_UNIT * PAGES; ++i) src[i] = pattern(i);
    if (middle != PAGE_READWRITE)
        CHECK(VirtualProtect(src + PAGE_UNIT, PAGE_UNIT, middle, &old));
    return src;
}

static void dispose(unsigned char *src)
{
    CHECK(VirtualFree(src, 0, MEM_RELEASE));
}

static void check_complete_equal(const unsigned char *dst, size_t off, size_t n)
{
    for (size_t i = 0; i < n; ++i) CHECK(dst[i] == pattern(off + i));
}

static void compare_attempt(unsigned char *orig, unsigned char *alt, size_t off,
                            size_t len, int want)
{
    unsigned char ref[TINY + 8], got[TINY + 8];
    CHECK(len <= TINY);
    memset(ref, SENTINEL, sizeof(ref));
    memset(got, SENTINEL, sizeof(got));
    int old = baseline(orig + off, ref + 3, len);
    int new = winmac_shadow_read_local_guarded(alt + off, got + 3, len);
    CHECK(old == want);
    CHECK(new == old);
    if (new) {
        CHECK(memcmp(got, ref, sizeof(got)) == 0);
        check_complete_equal(got + 3, off, len);
    }
    /* A failing attempt may have changed its requested scratch range only. */
    for (size_t i = 0; i < 3; ++i) CHECK(got[i] == SENTINEL);
    for (size_t i = 3 + len; i < sizeof(got); ++i) CHECK(got[i] == SENTINEL);
}

static void readable_and_readonly(void)
{
    unsigned char *ref = three_pages(PAGE_READONLY), *got = three_pages(PAGE_READONLY);
    compare_attempt(ref, got, 17, TINY, 1);
    compare_attempt(ref, got, PAGE_UNIT - 19, 97, 1);
    compare_attempt(ref, got, PAGE_UNIT + 1, 1, 1);
    compare_attempt(ref, got, PAGE_UNIT * 2 - 2, 2, 1); /* exact page-end */
    dispose(ref);
    dispose(got);
}

static void protection_failure_and_retry(void)
{
    unsigned char *ref = three_pages(PAGE_NOACCESS), *got = three_pages(PAGE_NOACCESS);
    compare_attempt(ref, got, PAGE_UNIT + 27, 16, 0); /* interior fail */
    compare_attempt(ref, got, PAGE_UNIT - 19, 97, 0); /* accessible prefix, not success */
    compare_attempt(ref, got, PAGE_UNIT - 1, 1, 1);   /* must not overread */
    compare_attempt(ref, got, PAGE_UNIT * 2 + 1, 16, 1);
    CHECK(VirtualFree(ref + PAGE_UNIT, PAGE_UNIT, MEM_DECOMMIT));
    CHECK(VirtualFree(got + PAGE_UNIT, PAGE_UNIT, MEM_DECOMMIT));
    compare_attempt(ref, got, PAGE_UNIT - 19, 97, 0); /* reserved, not committed */
    CHECK(VirtualAlloc(ref + PAGE_UNIT, PAGE_UNIT, MEM_COMMIT, PAGE_READWRITE) == ref + PAGE_UNIT);
    CHECK(VirtualAlloc(got + PAGE_UNIT, PAGE_UNIT, MEM_COMMIT, PAGE_READWRITE) == got + PAGE_UNIT);
    for (size_t i = PAGE_UNIT; i < PAGE_UNIT * 2; ++i) ref[i] = got[i] = pattern(i);
    compare_attempt(ref, got, PAGE_UNIT - 19, 97, 1);
    dispose(ref);
    dispose(got);
}

static DWORD protect_at(unsigned char *p)
{
    MEMORY_BASIC_INFORMATION info;
    CHECK(VirtualQuery(p, &info, sizeof(info)) == sizeof(info));
    return info.Protect;
}

static void guard_page(void)
{
    unsigned char *ref = three_pages(PAGE_READWRITE | PAGE_GUARD);
    unsigned char *got = three_pages(PAGE_READWRITE | PAGE_GUARD);
    CHECK(protect_at(ref + PAGE_UNIT) & PAGE_GUARD);
    CHECK(protect_at(got + PAGE_UNIT) & PAGE_GUARD);
    compare_attempt(ref, got, PAGE_UNIT - 19, 97, 0);
    const int still_guard = !!(protect_at(ref + PAGE_UNIT) & PAGE_GUARD);
    CHECK(!!(protect_at(got + PAGE_UNIT) & PAGE_GUARD) == still_guard);
    compare_attempt(ref, got, PAGE_UNIT + 1, 31, !still_guard);
    CHECK(!!(protect_at(got + PAGE_UNIT) & PAGE_GUARD)
          == !!(protect_at(ref + PAGE_UNIT) & PAGE_GUARD));
    dispose(ref);
    dispose(got);
}

/* Mirrors descriptor/metal.rs's order: read a group once, only on failure
 * retry its members one by one; apply each successful shadow before the next
 * read; never use partially overwritten scratch. Neither planner nor code
 * under test is allowed to bypass that coarse/local fault behavior. */
struct work { unsigned char dst[5][24], sequence[12]; size_t cursor; };
struct group { size_t off, end; unsigned int first, count; };
struct range { size_t off, len; };
static const struct group grouped[] = {
    {35, 44, 0, 1},
    {PAGE_UNIT - 16, PAGE_UNIT * 2 + 24, 1, 3},
    {PAGE_UNIT * 2 + 5001, PAGE_UNIT * 2 + 5018, 4, 1}
};
static const struct range shadows[] = {
    {35, 9}, {PAGE_UNIT - 16, 12}, {PAGE_UNIT - 8, PAGE_UNIT + 8},
    {PAGE_UNIT * 2, 24}, {PAGE_UNIT * 2 + 5001, 17}
};

static void refresh(reader read, const unsigned char *src, struct work *out)
{
    unsigned char scratch[PAGE_UNIT + 40], one[PAGE_UNIT + 8];
    memset(out, 0, sizeof(*out));
    memset(out->dst, SENTINEL, sizeof(out->dst));
    memset(scratch, 0xdd, sizeof(scratch));
    memset(one, 0xcc, sizeof(one));
    for (unsigned int g = 0; g < sizeof(grouped) / sizeof(*grouped); ++g) {
        const struct group *group = &grouped[g];
        out->sequence[out->cursor++] = (unsigned char)(0x10 + g);
        int whole = read(src + group->off, scratch, group->end - group->off);
        for (unsigned s = group->first; s < group->first + group->count; ++s) {
            const struct range *item = &shadows[s];
            const unsigned char *bytes;
            if (whole) bytes = scratch + (item->off - group->off);
            else {
                out->sequence[out->cursor++] = (unsigned char)(0x20 + s);
                if (!read(src + item->off, one, item->len)) continue;
                bytes = one;
            }
            out->sequence[out->cursor++] = (unsigned char)(0x30 + s);
            CHECK(item->len <= sizeof(out->dst[s]));
            memcpy(out->dst[s], bytes, item->len);
        }
    }
}

static void exact_ordered_fallback(void)
{
    unsigned char *ref = three_pages(PAGE_NOACCESS), *got = three_pages(PAGE_NOACCESS);
    struct work old, new;
    refresh(baseline, ref, &old);
    refresh(winmac_shadow_read_local_guarded, got, &new);
    static const unsigned char want[] = {
        0x10, 0x30, 0x11, 0x21, 0x31, 0x22, 0x23, 0x33, 0x12, 0x34
    };
    CHECK(old.cursor == sizeof(want));
    CHECK(new.cursor == sizeof(want));
    CHECK(memcmp(new.sequence, want, sizeof(want)) == 0);
    CHECK(memcmp(old.sequence, want, sizeof(want)) == 0);
    CHECK(memcmp(old.dst, new.dst, sizeof(new.dst)) == 0);
    for (size_t j = 0; j < sizeof(shadows) / sizeof(*shadows); ++j) {
        size_t valid = (j == 2 ? 0 : shadows[j].len);
        check_complete_equal(new.dst[j], shadows[j].off, valid);
        for (size_t k = valid; k < sizeof(new.dst[j]); ++k) CHECK(new.dst[j][k] == SENTINEL);
    }
    dispose(ref);
    dispose(got);
}

static void boundaries(void)
{
    unsigned char stack[32] = { 0 };
    CHECK(winmac_shadow_read_local_guarded(NULL, NULL, 0));
    CHECK(!winmac_shadow_read_local_guarded(NULL, stack, 1));
    CHECK(!winmac_shadow_read_local_guarded(stack, NULL, 1));
    CHECK(!winmac_shadow_read_local_guarded((void *)(UINTPTR_MAX - 2), stack, 8));
    CHECK(!winmac_shadow_read_local_guarded(stack, (void *)(UINTPTR_MAX - 2), 8));
    CHECK(!winmac_shadow_read_local_guarded(stack, stack + 1, 7));
}

static LONG outer_write_filter(const EXCEPTION_POINTERS *ep, const void *dst)
{
    const EXCEPTION_RECORD *r = ep->ExceptionRecord;
    return r->ExceptionCode == EXCEPTION_ACCESS_VIOLATION && r->NumberParameters >= 2 &&
           (r->ExceptionInformation[0] == 1 || r->ExceptionInformation[0] == 0) &&
           r->ExceptionInformation[1] == (ULONG_PTR)dst
           ? EXCEPTION_EXECUTE_HANDLER : EXCEPTION_CONTINUE_SEARCH;
}

static void destination_fault_is_not_swallowed(void)
{
    unsigned char *src = three_pages(PAGE_READWRITE), *dst = three_pages(PAGE_NOACCESS);
    unsigned char *inaccessible = dst + PAGE_UNIT;
    int forwarded = 0;
    __try { (void)winmac_shadow_read_local_guarded(src, inaccessible, 1); }
    __except (outer_write_filter(GetExceptionInformation(), inaccessible)) { forwarded = 1; }
    CHECK(forwarded);
    dispose(src);
    dispose(dst);
}

int main(void)
{
    readable_and_readonly();
    protection_failure_and_retry();
    guard_page();
    exact_ordered_fallback();
    boundaries();
    destination_fault_is_not_swallowed();
    puts("shadow-local-read: 6 suites passed");
    return 0;
}
FIXTURE

"${compile[@]}" -fno-builtin-memmove -c "$tmp/candidate.c" -o "$tmp/candidate.obj"
"${compile[@]}" -c "$tmp/fixture.c" -o "$tmp/fixture.obj"
"$gcc" -Wl,--no-insert-timestamp "$tmp/candidate.obj" "$tmp/fixture.obj" -o "$tmp/shadow-local-read.exe"

# The COFF format does not expose the handler's scope records through
# llvm-readobj --unwind. Decode those few PE structs after final linking and
# compare with disassembly and symbol RVAs. Merely seeing .pdata/.xdata (or
# even finding a handler elsewhere in main) does not prove this operation.
cat > "$tmp/check-scope.py" <<'PY'
from pathlib import Path
import re, struct, subprocess, sys

exe, llvm = Path(sys.argv[1]), Path(sys.argv[2])
data = exe.read_bytes()
def rd(fmt, off):
    return struct.unpack_from("<" + fmt, data, off)
def command(tool, *args):
    return subprocess.check_output([llvm / tool, *args, exe], text=True)

pe_at, = rd("I", 60)
machine, sec_count = rd("HH", pe_at + 4)
optional_at = pe_at + 24
opt_len, = rd("H", pe_at + 20)
magic, = rd("H", optional_at)
assert data[pe_at:pe_at + 4] == b"PE\0\0" and machine == 0x8664 and magic == 0x20b
base, = rd("Q", optional_at + 24)
exception_rva, exception_size = rd("II", optional_at + 112 + 3 * 8)
assert exception_rva and exception_size and exception_size % 12 == 0
sec_at = optional_at + opt_len
ranges = [rd("IIII", sec_at + n * 40 + 8) for n in range(sec_count)]
def file_off(rva, count):
    for virtual_size, start, raw_size, raw in ranges:
        if start <= rva and rva - start + count <= min(virtual_size, raw_size):
            return raw + rva - start
    raise AssertionError(f"unmappable RVA: {rva:#x} + {count:#x}")

symbol = "winmac_shadow_read_local_guarded"
symbols = {name: int(addr, 16) - base
           for addr, name in re.findall(r"^([0-9a-fA-F]+) \S (.+)$",
                                       command("llvm-nm"), re.M)}
sym_rva = symbols[symbol]
raw_exception = file_off(exception_rva, exception_size)
entry = [rd("III", raw_exception + i) for i in range(0, exception_size, 12)]
windows = [(start, end, unwind) for start, end, unwind in entry if start == sym_rva]
assert len(windows) == 1, "guarded reader lacks a single RUNTIME_FUNCTION"
start, end, unwind_rva = windows[0]
unwind_at = file_off(unwind_rva, 4)
version_flags, _, unwind_codes, _ = rd("BBBB", unwind_at)
assert version_flags & 7 == 1, "unexpected Windows x64 unwind version"
assert (version_flags >> 3) & 1, "guarded reader has no language exception handler"
handler_data_rva = unwind_rva + 4 + 2 * ((unwind_codes + 1) & ~1)
scope_fn, scope_count = rd("II", file_off(handler_data_rva, 8))
assert scope_fn == symbols["__C_specific_handler"], "wrong language handler"
assert scope_count == 1, "expected exactly one guarded operation"
low, high, filter_rva, recovery = rd("IIII", file_off(handler_data_rva + 8, 16))
assert start <= low < high <= end and start <= recovery < end
assert filter_rva == symbols["__filt_" + symbol], "not the source-only SEH filter"

dis = command("llvm-objdump", "-d", "--disassemble-symbols=" + symbol)
calls = [(int(addr, 16) - base, target)
         for addr, target in re.findall(
             r"^\s*([0-9a-fA-F]+):[^\n]*\bcallq?\s+0x[0-9a-fA-F]+\s+<([^>]+)>",
             dis, re.M)]
assert len(calls) == 1 and calls[0][1] == "memmove", "not one direct memmove call"
pc = calls[0][0]
assert low <= pc and pc + 5 < high, "memmove or its x64 return address is not guarded"
print(f"verified linked PE: x64 .pdata/+C SEH filter, scope {low:#x}..{high:#x}, "
      f"memmove call {pc:#x}, recovery {recovery:#x}")
PY
python3 "$tmp/check-scope.py" "$tmp/shadow-local-read.exe" "$llvm"

# Negative control: still an optimized PE with working unwind entries for the
# fixture, and this function still calls memmove, but without the guarded
# scope. A whole-image grep for exception-handling imports would accept this.
cat > "$tmp/unguarded.c" <<'C'
#include <stddef.h>
#include <string.h>
__declspec(noinline) int winmac_shadow_read_local_guarded(const void *src, void *dst, size_t n)
{
    memmove(dst, src, n);
    return 1;
}
C
"${compile[@]}" -fno-builtin-memmove -c "$tmp/unguarded.c" -o "$tmp/unguarded.obj"
"$gcc" -Wl,--no-insert-timestamp "$tmp/unguarded.obj" "$tmp/fixture.obj" -o "$tmp/unguarded.exe"
if python3 "$tmp/check-scope.py" "$tmp/unguarded.exe" "$llvm" > "$tmp/negative.log" 2>&1; then
    echo "SEH scope check accepted the unguarded reader" >&2
    exit 1
fi
grep -q 'guarded reader has no language exception handler' "$tmp/negative.log"
rm -- "$tmp/unguarded.c" "$tmp/unguarded.obj" "$tmp/unguarded.exe"
shasum -a 256 "$tmp/shadow-local-read.exe"
printf 'No process started. PE runtime suites not yet run: %s\n' "$tmp/shadow-local-read.exe"
built=1
