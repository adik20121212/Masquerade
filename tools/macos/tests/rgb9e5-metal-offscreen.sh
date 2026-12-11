#!/bin/sh
# Default is CPU only. The two Metal modes are independent and never run a game.
# After separate approval: WINMAC_ALLOW_OFFSCREEN_GPU=1 sh "$0" --run-metal-correctness
# Timing also requires WINMAC_ALLOW_OFFSCREEN_TIMING=1 and --run-metal-timing.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mode=${1:---check}
if [ "$#" -gt 1 ]; then
    echo "usage: $0 [--check|--run-metal-correctness|--run-metal-timing]" >&2
    exit 2
fi
case "$mode" in
    --check) ;;
    --run-metal-correctness|--run-metal-timing)
        if [ "${WINMAC_ALLOW_OFFSCREEN_GPU:-}" != 1 ]; then
            echo 'No Metal work started: require WINMAC_ALLOW_OFFSCREEN_GPU=1.' >&2
            exit 2
        fi
        if [ "$mode" = "--run-metal-timing" ] && [ "${WINMAC_ALLOW_OFFSCREEN_TIMING:-}" != 1 ]; then
            echo 'No Metal work started: timing additionally requires WINMAC_ALLOW_OFFSCREEN_TIMING=1.' >&2
            exit 2
        fi ;;
    *)
        echo "usage: $0 [--check|--run-metal-correctness|--run-metal-timing]" >&2
        exit 2 ;;
esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/winmac-rgb9e5-metal.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 2' HUP INT TERM
python3 - "$here/../metal-bridge.sh" "$tmp" <<'PY'
import ast
import hashlib
import math
from pathlib import Path
import re
import struct
import sys

bridge = Path(sys.argv[1]).read_text()
out = Path(sys.argv[2])
legacy = bridge.split('#define MFX_PACK_RGB9E5_MSL', 1)[1].split('\n\n', 1)[0]
quoted = r'"(?:\\.|[^"\\])*"'
for label, function, entry, expected in (
    ('stock', 'mfx_finish_pipeline(int idx)', 'mfx_finish_rgb9e5',
     'c1838c60e7ef307774b202f213e1e80ed073e53010f93066db558d27670316ab'),
    ('candidate', 'mfx_finish_rgb9e5_half0_pipeline(void)', 'mfx_finish_rgb9e5_half0',
     'ce440dc7498f90d4a9b9dea46bd9817bdfe489ba0e7824ebfc179b571c4efcd7'),
):
    body = bridge.split(function, 1)[1]
    code = body.split('NSString *source = ', 1)[1].split('        NSError *error', 1)[0]
    assert code.count('MFX_PACK_RGB9E5_MSL') == 1, function
    msl = ''.join(ast.literal_eval(s) for s in re.findall(quoted, code.replace('MFX_PACK_RGB9E5_MSL', legacy)))
    assert f'kernel void {entry}(' in msl and 'texture2d<float, access::read> src' in msl
    digest = hashlib.sha256(msl.encode()).hexdigest()
    if digest != expected:
        raise SystemExit(f'{label} production MSL changed: {digest}; review before offscreen validation')
    out.joinpath(f'{label}.metal').write_text(msl)
    print(f'{label} MSL {digest}')
calls = bridge.split('id<MTLComputePipelineState> fp = mfx_finish_for_output(out_tex, dst_rgb9e5, use_sharp);')[1:]
assert len(calls) == 2
for call in calls:
    dispatch = call.split('did_mfx = 1;', 1)[0]
    assert 'threadsPerThreadgroup:MTLSizeMake(8, 8, 1)' in dispatch

def expected_one_channel(encoded):
    x = struct.unpack('<e', struct.pack('<H', encoded))[0]
    e = max(-16, math.floor(math.log2(x))) + 16
    m = math.floor(math.ldexp(x, 24-e) + .5)
    if m == 512:
        e += 1
        m = math.floor(math.ldexp(x, 24-e) + .5)
    return e, m

examples = {1: 0x00000001, 0xff: 0x000000ff, 0x1ff: 0x000001ff,
            0x200: 0x08000100, 0x3fe: 0x080001ff, 0x3ff: 0x10000100,
            0x400: 0x10000100}
for encoded, expected_r in examples.items():
    e, m = expected_one_channel(encoded)
    assert e << 27 | m == expected_r
raw = sorted(set(examples) | set(range(0x400, 0x7801, 0x400)))
lines = ['static const struct { uint16_t bits; uint32_t exponent, mantissa; } edge_oracle[] = {']
for encoded in raw:
    e, m = expected_one_channel(encoded)
    lines.append(f'    {{0x{encoded:04x}u, 0x{e << 27:08x}u, {m}u}},')
lines.append('};')
out.joinpath('edge-oracle.h').write_text('\n'.join(lines) + '\n')
assert 1024 * 400 > 6 * 65536 + 3 * len(raw)
print(f'CPU edge oracle: {len(raw)} sole-max half exemplars × 3 channels')

PY
sh "$here/rgb9e5-half0.sh"
if [ "$mode" = "--check" ]; then
    echo 'CPU-only check passed. No native compiler, Metal device, or game was used.'
    exit 0
fi

cat > "$tmp/offscreen.m" <<'OBJC'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "edge-oracle.h"
#if WM_OFFSCREEN_CORRECTNESS_ONLY
enum { WIDTH = 1024, HEIGHT = 400 };
#else
enum { WIDTH = 1920, HEIGHT = 1080, BLOCKS = 8, REPS = 8, WARMUP_PAIRS = 4 };
#endif
enum { PIXELS = WIDTH * HEIGHT, TILE = 8, TIMEOUT_S = 8, EDGE_PREFIX = 6 * 65536,
       ORACLE_SIZE = sizeof edge_oracle / sizeof edge_oracle[0] };
enum { EDGE_DATA, POSITIVE_DATA, MIXED_DATA };
_Static_assert(PIXELS > EDGE_PREFIX + 3 * ORACLE_SIZE, "all half/permutation pixels and oracle must fit");
typedef struct { uint32_t w, h; float sharpness, pad; } Args;
static const MTLSize size = {WIDTH, HEIGHT, 1};

static BOOL finish(id<MTLCommandBuffer> cb)
{
    if (!cb) return NO;
    dispatch_semaphore_t terminal = dispatch_semaphore_create(0);
    if (!terminal) return NO;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        (void)done;
        dispatch_semaphore_signal(terminal);
    }];
    [cb commit];
    if (dispatch_semaphore_wait(terminal, dispatch_time(DISPATCH_TIME_NOW, (int64_t)TIMEOUT_S * NSEC_PER_SEC))) {
        fputs("Metal command timed out; no more test commands will be submitted.\n", stderr);
        return NO;
    }
    if (cb.status != MTLCommandBufferStatusCompleted) {
        fprintf(stderr, "Metal command failed: %s\n", cb.error.localizedDescription.UTF8String ?: "?");
        return NO;
    }
    return YES;
}

static id<MTLComputePipelineState> make_pipe(id<MTLDevice> d, const char *path, NSString *entry)
{
    NSError *error = nil;
    NSString *code = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:path]
                                               encoding:NSUTF8StringEncoding error:&error];
    id<MTLLibrary> lib = code ? [d newLibraryWithSource:code options:nil error:&error] : nil;
    id<MTLFunction> f = [lib newFunctionWithName:entry];
    id<MTLComputePipelineState> pipe = f ? [d newComputePipelineStateWithFunction:f error:&error] : nil;
    if (!pipe) fprintf(stderr, "Could not build production kernel %s: %s\n", entry.UTF8String,
                      error.localizedDescription.UTF8String ?: "?");
    return pipe;
}

static id<MTLTexture> make_tex(id<MTLDevice> d, MTLPixelFormat format, MTLTextureUsage usage)
{
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                               width:WIDTH height:HEIGHT mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = usage;
    return [d newTextureWithDescriptor:td];
}

static uint32_t rand_bits(uint32_t *state)
{
    uint32_t s = *state;
    s ^= s << 13; s ^= s >> 17; s ^= s << 5;
    return *state = s;
}

static void fill(uint16_t *p, unsigned mode)
{
    static const unsigned perm[6][3] = {{0,1,2},{0,2,1},{1,0,2},{1,2,0},{2,0,1},{2,1,0}};
    static const uint16_t unusual[] = {0x8000, 0xbc00, 0x7bfd, 0x7bfe, 0x7bff, 0x7c00, 0xfc00, 0x7e00, 0xfe00};
    uint32_t seed = 0x857cb5a3;
    for (size_t i = 0; i < PIXELS; ++i) {
        if (mode == EDGE_DATA && i < EDGE_PREFIX) {
            const uint16_t rgb[3] = {(uint16_t)(i / 6), 1, 0x3bff};
            for (unsigned c = 0; c < 3; ++c) p[4 * i + c] = rgb[perm[i % 6][c]];
        } else if (mode == EDGE_DATA && i < EDGE_PREFIX + 3 * ORACLE_SIZE) {
            size_t k = i - EDGE_PREFIX;
            for (unsigned c = 0; c < 3; ++c)
                p[4 * i + c] = c == k % 3 ? edge_oracle[k / 3].bits : 0;
        } else {
            for (unsigned c = 0; c < 3; ++c)
                p[4 * i + c] = (uint16_t)(0x2000u + rand_bits(&seed) % 0x4000u); // finite positives
            if (mode == MIXED_DATA && i % 31 == 0)
                p[4 * i + (i % 3)] = unusual[i % (sizeof unusual / sizeof unusual[0])];
        }
        p[4 * i + 3] = 0x3c00;
    }
    for (unsigned c = 0; c < 3; ++c) p[4 * (PIXELS - 1) + c] = 0x3c00;
}

static BOOL upload(id<MTLCommandQueue> q, id<MTLBuffer> cpu, id<MTLTexture> src)
{
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (!blit) return NO;
    [blit copyFromBuffer:cpu sourceOffset:0 sourceBytesPerRow:WIDTH * 8u sourceBytesPerImage:PIXELS * 8u sourceSize:size
               toTexture:src destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    return finish(cb);
}

static BOOL encode(id<MTLCommandBuffer> cb, id<MTLComputePipelineState> pipe,
                   id<MTLTexture> src, id<MTLTexture> dst, unsigned copies)
{
    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
    if (!enc) return NO;
    const Args a = {WIDTH, HEIGHT, 0.f, 0.f};
    [enc setComputePipelineState:pipe];
    [enc setTexture:src atIndex:0];
    [enc setTexture:dst atIndex:1];
    [enc setBytes:&a length:sizeof a atIndex:0];
    for (unsigned i = 0; i < copies; ++i)
        [enc dispatchThreadgroups:MTLSizeMake((WIDTH + TILE - 1) / TILE, (HEIGHT + TILE - 1) / TILE, 1)
            threadsPerThreadgroup:MTLSizeMake(TILE, TILE, 1)];
    [enc endEncoding];
    return YES;
}

static BOOL raw_run(id<MTLCommandQueue> q, id<MTLComputePipelineState> pipe,
                    id<MTLTexture> src, id<MTLTexture> dst, id<MTLBuffer> out, uint32_t sentinel)
{
    // Different destination sentinels ensure two skipped/short dispatches
    // cannot compare equal simply because they read the same stale output.
    uint32_t *words = out.contents;
    for (size_t i = 0; i < PIXELS; ++i) words[i] = sentinel;
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLBlitCommandEncoder> clear = [cb blitCommandEncoder];
    if (!clear) return NO;
    [clear copyFromBuffer:out sourceOffset:0 sourceBytesPerRow:WIDTH * 4u sourceBytesPerImage:PIXELS * 4u sourceSize:size
                toTexture:dst destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [clear endEncoding];
    if (!encode(cb, pipe, src, dst, 1)) return NO;
    id<MTLBlitCommandEncoder> readback = [cb blitCommandEncoder];
    if (!readback) return NO;
    [readback copyFromTexture:dst sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:size
                     toBuffer:out destinationOffset:0 destinationBytesPerRow:WIDTH * 4u destinationBytesPerImage:PIXELS * 4u];
    [readback endEncoding];
    return finish(cb);
}

static BOOL compare_raw(const char *name, const uint16_t *input, const uint32_t *a, const uint32_t *b)
{
    size_t diff = 0;
    for (size_t i = 0; i < PIXELS; ++i) if (a[i] != b[i]) {
        if (diff++ < 12)
            fprintf(stderr, "%s (%zu,%zu) half=(%04x,%04x,%04x) packed %08x != %08x\n",
                name, i % WIDTH, i / WIDTH, (unsigned)input[4 * i], (unsigned)input[4 * i + 1],
                (unsigned)input[4 * i + 2], a[i], b[i]);
    }
    printf("%s: %u raw R32Uint words compared, %zu different\n", name, (unsigned)PIXELS, diff);
    const uint32_t unit = (16u << 27) | (256u << 18) | (256u << 9) | 256u;
    if (a[PIXELS - 1] != unit || b[PIXELS - 1] != unit) {
        fprintf(stderr, "%s: known RGB=(1,1,1) sentinel did not produce %08x\n", name, unit);
        return NO;
    }
    return diff == 0;
}

static BOOL compare_oracle(const uint32_t *stock, const uint32_t *candidate)
{
    size_t stock_bad = 0, candidate_bad = 0;
    for (unsigned j = 0; j < ORACLE_SIZE; ++j) for (unsigned c = 0; c < 3; ++c) {
        size_t i = EDGE_PREFIX + 3u * j + c;
        uint32_t expected = edge_oracle[j].exponent | (edge_oracle[j].mantissa << (9u * c));
        if (stock[i] != expected && stock_bad++ < 12)
            fprintf(stderr, "Baseline CPU oracle mismatch half=%04x channel=%u stock=%08x expected=%08x\n",
                    (unsigned)edge_oracle[j].bits, c, stock[i], expected);
        if (candidate[i] != expected && candidate_bad++ < 12)
            fprintf(stderr, "Candidate CPU oracle mismatch half=%04x channel=%u candidate=%08x expected=%08x\n",
                    (unsigned)edge_oracle[j].bits, c, candidate[i], expected);
    }
    printf("Sole-max CPU oracle: %u pixels; baseline mismatches %zu, candidate mismatches %zu\n",
           3u * (unsigned)ORACLE_SIZE, stock_bad, candidate_bad);
    if (stock_bad) fputs("BASELINE_ORACLE_MISMATCH: baseline itself differs; do not attribute this to the candidate.\n", stderr);
    return !stock_bad && !candidate_bad;
}

#if !WM_OFFSCREEN_CORRECTNESS_ONLY
static BOOL sample(id<MTLCommandQueue> q, id<MTLComputePipelineState> pipe,
                   id<MTLTexture> src, id<MTLTexture> dst, double *ms)
{
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [q commandBuffer];
        if (!encode(cb, pipe, src, dst, REPS) || !finish(cb)) return NO;
        if (ms) {
            double start = cb.GPUStartTime, end = cb.GPUEndTime;
            *ms = start > 0.0 && end > start && isfinite(start) && isfinite(end) ? 1000.0 * (end - start) / REPS : 0.0;
        }
        return YES;
    }
}

static int compare_double(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static double median(double *v, unsigned n)
{
    qsort(v, n, sizeof *v, compare_double);
    return n % 2 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) * .5;
}

static BOOL bench(const char *name, id<MTLCommandQueue> q, id<MTLComputePipelineState> a,
                  id<MTLComputePipelineState> b, id<MTLTexture> src, id<MTLTexture> dst)
{
    for (unsigned i = 0; i < WARMUP_PAIRS; ++i)
        if (!sample(q, a, src, dst, NULL) || !sample(q, b, src, dst, NULL)) return NO;
    double stock[2 * BLOCKS], candidate[2 * BLOCKS], deltas[BLOCKS];
    for (unsigned i = 0; i < BLOCKS; ++i) {
        unsigned j = 2 * i;
        // Alternating ABBA/BAAB avoids confounding the pipeline with clock or order.
        if ((i & 1u) == 0) {
            if (!sample(q, a, src, dst, &stock[j]) || !sample(q, b, src, dst, &candidate[j])
                || !sample(q, b, src, dst, &candidate[j + 1]) || !sample(q, a, src, dst, &stock[j + 1])) return NO;
        } else {
            if (!sample(q, b, src, dst, &candidate[j]) || !sample(q, a, src, dst, &stock[j])
                || !sample(q, a, src, dst, &stock[j + 1]) || !sample(q, b, src, dst, &candidate[j + 1])) return NO;
        }
        if (!stock[j] || !candidate[j] || !stock[j + 1] || !candidate[j + 1]) {
            printf("%s: Metal GPU timestamps unavailable; no timing reported\n", name);
            return YES;
        }
        deltas[i] = .5 * (stock[j] + stock[j + 1] - candidate[j] - candidate[j + 1]);
    }
    const unsigned n = 2 * BLOCKS;
    double sa = median(stock, n), sb = median(candidate, n), delta = median(deltas, BLOCKS);
    unsigned p95 = (95 * n + 99) / 100 - 1;
    printf("%s: GPU ms/dispatch stock median %.4f p95 %.4f, candidate median %.4f p95 %.4f,"
           " paired stock-minus-candidate %.4f (positive = faster, %u pairs, %d dispatches per CB)\n",
           name, sa, stock[p95], sb, candidate[p95], delta, n, REPS);
    return YES;
}

#endif // !WM_OFFSCREEN_CORRECTNESS_ONLY

int main(int argc, char **argv)
{
    if (argc != 3) return 2;
    @autoreleasepool {
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        if (!d) { puts("SKIP: no Metal device; no kernel was run."); return 77; }
        printf("Offscreen only: %s, %ux%u, RGBA16Float to R32Uint, one mip/slice, zero sharpening\n",
               d.name.UTF8String ?: "Metal device", (unsigned)WIDTH, (unsigned)HEIGHT);
        id<MTLCommandQueue> q = [d newCommandQueue];
        id<MTLComputePipelineState> a = make_pipe(d, argv[1], @"mfx_finish_rgb9e5");
        id<MTLComputePipelineState> b = make_pipe(d, argv[2], @"mfx_finish_rgb9e5_half0");
        id<MTLTexture> src = make_tex(d, MTLPixelFormatRGBA16Float, MTLTextureUsageShaderRead);
        id<MTLTexture> dst = make_tex(d, MTLPixelFormatR32Uint, MTLTextureUsageShaderWrite);
        id<MTLBuffer> in = [d newBufferWithLength:PIXELS * 8u options:MTLResourceStorageModeShared];
        id<MTLBuffer> out_a = [d newBufferWithLength:PIXELS * 4u options:MTLResourceStorageModeShared];
        id<MTLBuffer> out_b = [d newBufferWithLength:PIXELS * 4u options:MTLResourceStorageModeShared];
        if (!q || !a || !b || !src || !dst || !in || !out_a || !out_b) return 1;
        if (a.maxTotalThreadsPerThreadgroup < TILE * TILE || b.maxTotalThreadsPerThreadgroup < TILE * TILE) return 1;
#if WM_OFFSCREEN_CORRECTNESS_ONLY
        const unsigned last_mode = EDGE_DATA;
#else
        const unsigned last_mode = MIXED_DATA;
#endif
        const char *names[] = {"all half encodings, RGB permutations, sole-max CPU oracle", "finite-positive", "mixed-exceptional"};
        for (unsigned mode = EDGE_DATA; mode <= last_mode; ++mode) {
            fill(in.contents, mode);
            if (!upload(q, in, src) || !raw_run(q, a, src, dst, out_a, 0x11223344u)
                || !raw_run(q, b, src, dst, out_b, 0x55667788u)) return 1;
            BOOL equal = compare_raw(names[mode], in.contents, out_a.contents, out_b.contents);
            BOOL oracle = mode != EDGE_DATA || compare_oracle(out_a.contents, out_b.contents);
            if (!equal || !oracle) {
                fputs("CORRECTNESS_FAILED: leave the candidate off; no timing ran.\n", stderr);
                return 3;
            }
        }
#if WM_OFFSCREEN_CORRECTNESS_ONLY
        puts("CORRECTNESS_PASS: exactly two offscreen compute dispatches; no warmup or timing ran.");
#else
        for (unsigned mode = POSITIVE_DATA; mode <= MIXED_DATA; ++mode) {
            fill(in.contents, mode);
            if (!upload(q, in, src) || !bench(names[mode], q, a, b, src, dst)) return 1;
        }
        puts("TIMING_DONE: offscreen kernel timing only; no game FPS or launcher changes.");
#endif
        return 0;
    }
}
OBJC

python3 - "$mode" "$tmp" "${CC:-/usr/bin/clang}" <<'PY'
import os
import signal
import subprocess
import sys

mode, work, compiler = sys.argv[1:]
tiny = mode == '--run-metal-correctness'
limit = 15 if tiny else 55
# Fresh process group owned by this worker: compiler and, after exec, just
# the fixture. No global pkill, no Wine, and no attempt to signal a driver.
commands = ('"$1" -O2 -fobjc-arc -Wall -Wextra -Werror -framework Foundation -framework Metal '
            '-DWM_OFFSCREEN_CORRECTNESS_ONLY="$2" "$3/offscreen.m" -o "$3/offscreen" '
            '&& exec "$3/offscreen" "$3/stock.metal" "$3/candidate.metal"')
print(f'External deadline: {limit}s, covering compile, device, PSO creation, and commit.', flush=True)
p = subprocess.Popen(['/bin/sh', '-c', commands, 'offscreen-worker', compiler, str(int(tiny)), work],
                     start_new_session=True)
try:
    code = p.wait(timeout=limit)
except (subprocess.TimeoutExpired, KeyboardInterrupt):
    print('External deadline or interruption: stopping only the isolated fixture process group. '
          'This does not guarantee cancellation of GPU work already submitted.', file=sys.stderr, flush=True)
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            # The session leader cannot be reused while our child is unreaped.
            if os.getpgid(p.pid) == p.pid:
                os.killpg(p.pid, sig)
        except ProcessLookupError:
            break
        try:
            p.wait(timeout=0.5)
            break
        except subprocess.TimeoutExpired:
            pass
    raise SystemExit(124)
if code == 77:
    print('OFFSCREEN_SKIPPED (no device); not a pass.', file=sys.stderr)
raise SystemExit(code if code >= 0 else 128 - code)
PY
