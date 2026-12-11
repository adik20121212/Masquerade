#!/bin/sh
# CPU arithmetic and source guards only; no Metal compiler, Metal device, or game.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
python3 - "$here/../metal-bridge.sh" <<'PY'
import ast
import hashlib
import itertools
import math
from pathlib import Path
import re
import struct
import sys

source = Path(sys.argv[1]).read_text()
macro = source.split('#define MFX_PACK_RGB9E5_MSL', 1)[1].split('\n\n', 1)[0]
quoted = r'"(?:\\.|[^"\\])*"'
legacy = ''.join(ast.literal_eval(x) for x in re.findall(quoted, macro))
assert hashlib.sha256(legacy.encode()).hexdigest() == '5055b18702b70abb5baceece39f4ce904c61242af466e1559a09d1683d6dfe5d'
kernel = source.split('"kernel void mfx_finish_rgb9e5_half0', 1)[1].split('NSError *error', 1)[0]
guard = int(re.search(r'if \(any\(bits > uint3\(0x([0-9a-f]+)u\)\)\)', kernel)[1], 16)
bias = int(re.search(r'int\(peak >> 23u\) - (\d+)', kernel)[1])
reciprocal_bias = int(re.search(r'as_type<float>\(\((\d+)u - e\) << 23u\)', kernel)[1])
assert 'texture2d<float, access::read> src' in kernel
assert 'if (uint(as_type<float>(peak) * scale + 0.5f) == 512u) { scale *= 0.5f; e += 1u; }' in kernel
assert 'uint3 m = min(uint3(511u), uint3(c * scale + 0.5f));' in kernel
assert 'm.r | (m.g << 9u) | (m.b << 18u) | (e << 27u)' in kernel
assert 'pack_rgb9e5(c), 0u, 0u, 0u), p); return;' in kernel
assert 'log2(' not in kernel and 'exp2(' not in kernel

selector = source.split('mfx_finish_for_output(id<MTLTexture>', 1)[1].split('Cached MetalFX scaler', 1)[0]
assert 'dst_rgb9e5 && sharpness == 0.0f && mfx_rgb9e5_fast_on() && src.pixelFormat == MTLPixelFormatRGBA16Float' in selector
assert 'if (candidate) return candidate;' in selector and 'return mfx_finish_pipeline(dst_rgb9e5 ? 1 : 0);' in selector
assert 'enabled = v && strcmp(v, "1") == 0;' in source.split('static int mfx_rgb9e5_fast_on', 1)[1].split('mfx_finish_rgb9e5_half0_pipeline', 1)[0]
assert source.count('mfx_finish_for_output(out_tex, dst_rgb9e5, use_sharp);') == 2
assert 'if (a.sharpness <= 0.001f) return c;' in source  # unchanged stock branch

def bits(x):
    return struct.unpack('<I', struct.pack('<f', x))[0]

def value(u):
    return struct.unpack('<f', struct.pack('<I', u))[0]

def half(u):
    return struct.unpack('<e', struct.pack('<H', u))[0]

def f32(x):
    return value(bits(x))

def sanitized(x):
    return min(65408., max(0., x)) if math.isfinite(x) else 0.

def rounded(x):
    return int(f32(x + .5))

denoms = [math.ldexp(1., i - 24) for i in range(32)]
fast_scales = [value((reciprocal_bias - i) << 23) for i in range(32)]

def ref_e(peak):
    e = max(-16, math.floor(math.log2(peak)) if peak > 0. else -16) + 16
    return e, rounded(peak / denoms[e]) == 512

def fast_e(u):
    e = max(0, (u >> 23) - bias)
    return e, rounded(value(u) * fast_scales[e]) == 512

def pack(m, e):
    return m[0] | (m[1] << 9) | (m[2] << 18) | (e << 27)

def ref(rgb):
    c = tuple(map(sanitized, rgb))
    e, carry = ref_e(max(c))
    e += carry
    return pack([min(511, rounded(x / denoms[e])) for x in c], e)

def guarded_candidate(rgb):
    u = tuple(map(bits, rgb))
    if max(u) > guard:
        return ref(rgb), False
    e, carry = fast_e(max(u))
    scale = fast_scales[e] * (.5 if carry else 1.)
    return pack([min(511, rounded(x * scale)) for x in rgb], e + carry), True

assert value(guard) == half(0x7bfc) == 65408.
for u in (0x8000, 0xbc00, 0x7bfd, 0x7bfe, 0x7bff, 0x7c00, 0xfc00, 0x7e00, 0xfe00):
    assert guarded_candidate((half(u), 1., 2.))[1] is False, hex(u)
for u in (0, 1, 0x03ff, 0x0400, 0x7bfc):
    assert guarded_candidate((half(u), 1., 2.))[1] is True, hex(u)
assert any(ref_e(half(i))[1] for i in range(0x3bfc, 0x3c00))

pairs = triples = carries = taken = fallback = 0
for b in range(1 << 16):
    h = half(b)
    x = sanitized(h)
    expected = ref_e(x)
    assert fast_e(bits(x)) == expected, hex(b)
    carries += expected[1]
    # Every possible final shared exponent when this value is any one RGB channel.
    for e in range(expected[0] + expected[1], 32):
        assert min(511, rounded(x / denoms[e])) == min(511, rounded(x * fast_scales[e])), (hex(b), e)
        pairs += 1
    for rgb in itertools.permutations((h, half(1), half(0x3bff))):
        output, used_fast = guarded_candidate(rgb)
        assert output == ref(rgb), (hex(b), rgb, output)
        triples += 1
        taken += used_fast
        fallback += not used_fast
assert pairs == 1589701 and triples == 393216 and carries > 0 and taken > 0 and fallback > 0
print(f'RGB9E5 CPU: 65,536 half encodings; {pairs:,} channel/exponent pairs; {triples:,} packed u32 comparisons')
print(f'RGB9E5 CPU: {carries} carry cases, {taken:,} fast triples, {fallback:,} fallback triples; guard checks passed')
PY
