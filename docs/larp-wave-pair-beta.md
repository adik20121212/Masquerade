# Beta experiment: paired ScreenProbes exchanges

Offline until a separate runtime approval. The shipping path and the downloaded pack are unchanged. Active binaries and existing profiles are untouched.
Run python3 tools/macos/larp-wave-pair.py to validate locally. This writes no persistent shader data.
An explicit --prepare <new-private-directory> outside the checkout and original pack prepares exactly four read-only compute payloads for a later controlled A/B. It does not activate them or copy the stock pack.

## What changed

Two byte-distinct LARP RC4 DXIL shaders, each aliased under two IDs, request Wave32 and 64×1×1 threads. The Wave32 halves publish a validity flag and an independently computed payload through the same two LDS dwords. The stock sequence is write, fence, read, fence, repeated for each value.

The candidate adds two dwords for the payload. Both values are published before one mode-9 group/TGSM fence; both are read before the second group/TGSM fence. The latter stays in place before other exchanges and all loop iterations. The IR retains all wave operations, global-resource accesses, branch edges, and loop exit conditions. The targeted four fence calls become two per iteration of that block, and the whole shader contains 11 rather than 13 static barriers. This is not the game's temporal resolve shader 34fb.

The tool requires full original SHA-256 matches for all four files and the exact expected SSA shape. It assembles and validates both baseline and candidate DXIL with the existing local DXC library, and compares the complete public binding/signature parts against the original. It refuses changed Workgroup or WaveSize declarations. The standalone CPU schedule proof is cargo test -p winmac-shader --test two_wave_exchange. Removing either of the two retained fences produces a counterexample.

## Activation requirements

- Both diagnostic arms use the original LARP pack and the same pinned tracing-only 64-ID selection. A is entered with --larp-wave-pair=off; B uses --larp-wave-pair=<prepared-private-folder>. These options are accepted only with series-x --diagnostic --tracing-only. They do not install or build anything.
- The mode stays blocked until an authorized build's exact PE, Metal library and Wine shim SHA-256 are recorded in a read-only owner-only receipt, together with one fresh independently cloned checkpoint pair, its content hash, and the stock loader-visible manifest SHA-256. Existing diagnostic receipts and blocked-run state are not reused or cleared. Both arms use that one staged runtime and pristine copies of the same checkpoint.
- The receipt format is one line: `LARP-WAVE-PAIR-V1 PE_SHA SO_SHA DLL_SHA pair-abcdefgh CHECKPOINT_SHA STOCK_MANIFEST_SHA`. To print the last field without writing anything, use `/usr/bin/python3 -I -S tools/macos/larp-wave-pair.py --stock-sha256`. It hashes the sorted filename/SHA-256 manifest of all 158 root inputs the runtime loader can read: 87 DXIL, 64 views and 7 interfaces, including unselected shaders. Nested heap/NVIDIA alternatives are not loaded by this path. The receipt and the stock byte set must stay unchanged between A and B; both are checked at preflight and before passing control to Wine.
- Only B supplies the four exact private overlay candidates. Its directory must contain exactly those four read-only files, with their pinned byte lengths and full SHA-256. A must not supply an overlay. All other shaders and sidecars remain stock. Do not replace the original directory.
- At the actual candidate compute PSO, validate reflection group size 64×1×1 and runtime threadExecutionWidth == 32 before publication. On mismatch, use the **stock LARP replacement** for that shader; falling back to the original translation is not equivalent under native RT-only mode. No unsafe fallback or silent missing pass.
- Record candidate acceptance, shader hash, PSO, group/width, RT dropped/empty counts, and real FPS. Compare the same warmed scene for 60–120 seconds in each arm. Reuse the same game, effects, profile, resolution and frame generation. Compare matching rendered buffers, temporal transitions and running-frame times. If keys change, warm them before timing.
- No speedup has been measured. Drop the experiment if the affected dispatches are rare, image/RT results diverge, Wave32 cannot be verified, or the measured marginal pass/frame cost does not improve beyond repeated baseline noise.

Never commit the downloaded pack, generated shaders, or captures.
