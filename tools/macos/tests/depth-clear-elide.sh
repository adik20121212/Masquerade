#!/bin/sh
# CPU fixture: extract the same packet predicate called by the native Metal bridge.
# The backing checks use Foundation mocks, never a Metal device, Wine, or the game.
set -eu
bridge="${1:-$(dirname "$0")/../metal-bridge.sh}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/winmac-d16-clear-test.XXXXXXXX")
trap 'rm -f "$tmp/test.c" "$tmp/test" "$tmp/backing.m" "$tmp/backing"; rmdir "$tmp"' EXIT HUP INT TERM
cat > "$tmp/test.c" <<'C'
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint64_t u64;
enum { K_PASS=5, K_END_PASS=6, K_SYNC_DEPTH=23 };
C
if ! awk '
/^\/\/ D16_CLEAR_ELIDE_PACKET_BEGIN$/ { take=1; seen=1; next }
/^\/\/ D16_CLEAR_ELIDE_PACKET_END$/ { take=0; done=1; next }
take { print }
END { if (!seen || !done) exit 1 }
' "$bridge" >> "$tmp/test.c"; then
    # RED baseline: the unmodified bridge has no safe overwrite elision.
    printf '%s\n' '#define d16_clear_elide_packet(...) 0' >> "$tmp/test.c"
fi
if ! awk '
/^\/\/ D16_CLEAR_ELIDE_OBLIGATION_BEGIN$/ { take=1; seen=1; next }
/^\/\/ D16_CLEAR_ELIDE_OBLIGATION_END$/ { take=0; done=1; next }
take { print }
END { if (!seen || !done) exit 1 }
' "$bridge" >> "$tmp/test.c"; then
    # RED against packet-only draft: it cannot track rejected render encoding.
    cat >> "$tmp/test.c" <<'C'
struct d16_clear_obligation { u64 pass_at, end_at; };
static int d16_clear_owe(struct d16_clear_obligation *o, u64 a) { (void)o; (void)a; return 0; }
static int d16_clear_note_pass(struct d16_clear_obligation *o, u64 a, int r) { (void)o; (void)a; return r; }
static int d16_clear_end_ready(const struct d16_clear_obligation *o, u64 a, int r) { (void)o; (void)a; return r; }
static int d16_clear_can_commit(const struct d16_clear_obligation *o) { (void)o; return 1; }
C
fi
cat >> "$tmp/test.c" <<'C'
#define HEAD(op, n) ((u64)(op) | ((u64)(n) << 16))
#define E(code) do { ++checks; if (!(code)) { fprintf(stderr, "line %d failed: %s\n", __LINE__, #code); return 1; } } while (0)
int main(void)
{
    unsigned checks = 0;
    enum { SYNC=2, PASS=8, END=61, N=62 };
    const u64 depth_root = 77;
    u64 w[N + 4] = {
        [0] = HEAD(2, 1), [1] = HEAD(2, 1), [SYNC] = HEAD(K_SYNC_DEPTH, 6),
        [SYNC + 1] = 0, [SYNC + 2] = 20, [SYNC + 3] = 21, [SYNC + 4] = 2048, [SYNC + 5] = 2048,
        [PASS] = HEAD(K_PASS, 53), [PASS + 41] = depth_root,
        [PASS + 43] = 1, [PASS + 44] = 0x3f000000, [PASS + 49] = 2048,
        [PASS + 50] = 2048, [PASS + 51] = 1, [PASS + 52] = 1,
        [END] = HEAD(K_END_PASS, 1), [N] = HEAD(2, 1),
    };
    (void)w;
    E(d16_clear_elide_packet(w, N, SYNC, depth_root, 2048, 2048));
    E(d16_clear_elide_packet(w, N + 1, SYNC, depth_root, 2048, 2048));
    E(!d16_clear_elide_packet(w, N - 1, SYNC, depth_root, 2048, 2048));
    E(!d16_clear_elide_packet(w, N, UINT64_MAX, depth_root, 2048, 2048));
    E(!d16_clear_elide_packet(w, N, SYNC, 0, 2048, 2048));
    E(!d16_clear_elide_packet(w, N, SYNC, 88, 2048, 2048));
    E(!d16_clear_elide_packet(w, N, SYNC, depth_root, 2049, 2048));
    E(!d16_clear_elide_packet(w, N, SYNC, depth_root, 2048, 0));
    const struct { unsigned at; u64 word; } bad[] = {
        {SYNC, HEAD(K_SYNC_DEPTH, 7)}, {SYNC + 1, 2}, {SYNC + 2, 0}, {SYNC + 3, 0},
        {SYNC + 3, 20}, {SYNC + 4, 2047}, {SYNC + 5, 2049},
        {PASS, HEAD(2, 1)}, {PASS, HEAD(K_PASS, 52)}, {PASS, HEAD(K_PASS, 54)}, {PASS, HEAD(K_PASS, 53) | (1ull << 32)},
        {PASS + 1, 901}, {PASS + 5, 33}, {PASS + 41, 21}, {PASS + 42, 1}, {PASS + 42, 1ull << 16},
        {PASS + 43, 0}, {PASS + 43, 2}, {PASS + 43, 257}, {PASS + 43, 4},
        {PASS + 44, 0x3f800001}, {PASS + 44, 0x7fc00000}, {PASS + 44, 1ull << 32},
        {PASS + 45, 77}, {PASS + 49, 2047}, {PASS + 50, 2047},
        {PASS + 51, 2}, {PASS + 52, 6},
        {END, HEAD(21, 17)}, {END, HEAD(14, 6)}, {END, HEAD(K_END_PASS, 2)},
    };
    for (unsigned i = 0; i < sizeof bad / sizeof *bad; i++) {
        u64 old = w[bad[i].at];
        w[bad[i].at] = bad[i].word;
        E(!d16_clear_elide_packet(w, N, SYNC, depth_root, 2048, 2048));
        w[bad[i].at] = old;
    }
    w[PASS + 44] = 0;
    E(d16_clear_elide_packet(w, N, SYNC, depth_root, 2048, 2048));
    w[PASS + 44] = 0x3f800000;
    E(d16_clear_elide_packet(w, N, SYNC, depth_root, 2048, 2048));
    struct d16_clear_obligation owed = {0};
    E(d16_clear_can_commit(&owed));
    E(!d16_clear_owe(&owed, UINT64_MAX - 58));
    E(d16_clear_can_commit(&owed));
    E(d16_clear_owe(&owed, SYNC));
    E(!d16_clear_can_commit(&owed)); // neither prefix nor final may publish
    E(!d16_clear_owe(&owed, PASS));
    E(!d16_clear_note_pass(&owed, PASS + 1, 1)); // wrong packet despite an encoder
    E(!d16_clear_note_pass(&owed, PASS, 0));     // render creation failed
    E(!d16_clear_end_ready(&owed, END, 1));     // still no accepted K_PASS
    E(!d16_clear_can_commit(&owed));
    E(d16_clear_note_pass(&owed, PASS, 1));
    E(!d16_clear_note_pass(&owed, PASS, 1)); // duplicate, not another K_PASS
    E(!d16_clear_end_ready(&owed, END + 1, 1));
    E(!d16_clear_end_ready(&owed, END, 0)); // mismatched/lost active encoder
    E(!d16_clear_can_commit(&owed));        // K_PASS success alone never releases
    E(d16_clear_end_ready(&owed, END, 1));
    owed = (struct d16_clear_obligation){0}; // production does this AFTER endEncoding
    E(d16_clear_can_commit(&owed));
    E(d16_clear_end_ready(&owed, END, 0)); // stock empty EndPass remains accepted
    E(!d16_clear_note_pass(&owed, PASS, 0)); // stock nil render remains rejected
    printf("depth clear elision: %u source-linked CPU checks passed\n", checks);
    return 0;
}
C
${CC:-/usr/bin/clang} -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -O1 "$tmp/test.c" -o "$tmp/test"
"$tmp/test"

cat > "$tmp/backing.m" <<'OBJC'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
typedef uint64_t u64;
@interface FakeHeap : NSObject
@property MTLHeapType type;
@end
@implementation FakeHeap
@end
@interface FakeTexture : NSObject
@property (nonatomic, strong) id parentTexture, buffer, heap;
@property IOSurfaceRef iosurface;
@property NSUInteger width, height, depth, arrayLength, mipmapLevelCount, sampleCount;
@property MTLPixelFormat pixelFormat;
@property MTLTextureType textureType;
@property MTLStorageMode storageMode;
@property MTLTextureUsage usage;
@property BOOL isSparse, isAliasable;
@end
@implementation FakeTexture
@end
OBJC
awk '
/^\/\/ D16_CLEAR_ELIDE_BACKING_BEGIN$/ { take=1; seen=1; next }
/^\/\/ D16_CLEAR_ELIDE_BACKING_END$/ { take=0; done=1; next }
take { print }
END { if (!seen || !done) exit 1 }
' "$bridge" >> "$tmp/backing.m"
cat >> "$tmp/backing.m" <<'OBJC'
#define E(code) do { ++checks; if (!(code)) { fprintf(stderr, "line %d failed: %s\n", __LINE__, #code); return 1; } } while (0)
#define REJECT(prop, val) do { __typeof__(t.prop) old = t.prop; t.prop = (val); \
    E(!d16_clear_root_texture(tex, MTLPixelFormatDepth16Unorm, 2048, 2048, 1)); t.prop = old; } while (0)
int main(void)
{
    @autoreleasepool {
        unsigned checks = 0;
        FakeTexture *t = [FakeTexture new];
        id<MTLTexture> tex = (id<MTLTexture>)t;
        t.width = t.height = 2048;
        t.depth = t.arrayLength = t.mipmapLevelCount = t.sampleCount = 1;
        t.pixelFormat = MTLPixelFormatDepth16Unorm;
        t.textureType = MTLTextureType2D;
        t.storageMode = MTLStorageModePrivate;
        t.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        E(!d16_clear_root_texture(nil, MTLPixelFormatDepth16Unorm, 2048, 2048, 1));
        E(d16_clear_root_texture(tex, MTLPixelFormatDepth16Unorm, 2048, 2048, 1));
        FakeHeap *pool = [FakeHeap new];
        pool.type = MTLHeapTypeAutomatic;
        t.heap = pool;
        E(d16_clear_root_texture(tex, MTLPixelFormatDepth16Unorm, 2048, 2048, 1));
        pool.type = MTLHeapTypePlacement;
        E(!d16_clear_root_texture(tex, MTLPixelFormatDepth16Unorm, 2048, 2048, 1));
        pool.type = MTLHeapTypeAutomatic;
        REJECT(parentTexture, [FakeTexture new]); REJECT(width, 1024); REJECT(height, 1024);
        REJECT(depth, 2); REJECT(arrayLength, 2); REJECT(mipmapLevelCount, 2); REJECT(sampleCount, 2);
        REJECT(pixelFormat, MTLPixelFormatDepth32Float); REJECT(textureType, MTLTextureType2DArray);
        REJECT(textureType, MTLTextureTypeCube); REJECT(storageMode, MTLStorageModeShared);
        REJECT(buffer, [NSObject new]); REJECT(iosurface, (IOSurfaceRef)(uintptr_t)1);
        REJECT(isSparse, YES); REJECT(isAliasable, YES); REJECT(usage, MTLTextureUsageShaderRead);
        t.pixelFormat = MTLPixelFormatR16Uint;
        t.usage = MTLTextureUsageShaderRead;
        E(d16_clear_root_texture(tex, MTLPixelFormatR16Uint, 2048, 2048, 0));
        E(!d16_clear_root_texture(tex, MTLPixelFormatR16Uint, 2048, 2048, 1));
        E(!d16_clear_root_texture(tex, MTLPixelFormatDepth16Unorm, 2048, 2048, 0));
        printf("depth clear elision: %u source-linked backing mock checks passed\n", checks);
        return 0;
    }
}
OBJC
${CC:-/usr/bin/clang} -fobjc-arc -Wall -Wextra -Werror -fsanitize=address,undefined -O1 "$tmp/backing.m" -framework Foundation -o "$tmp/backing"
"$tmp/backing"
