# LarpCity RC4 review for local Beta

Source: [LarpCity Linux RC4 release and changelog](https://github.com/larpcity/larp/releases/tag/v1.3.1-linux-rc.4), pinned source commit `8e011c6809c5e4c0c1b7277e6011064da3fc4e16` (GPL-3.0-or-later).

## Ported or adapted

- RC4 #3436, implication portion: read-only BDD implication. Does not add complement/intersection nodes for a query. The rest of the BDD/CFG rewrite is not imported; this is translator work, not a measured gameplay speedup.
- RC4 #5313: ignore empty/non-absolute implicit storage environment paths; preserve explicit WinMac configuration.
- RC4 session-watch/copy accounting, adapted to the native Metal path: `WINMAC_METAL_SESSION_WATCH=1` adds a line beside the existing Metal frame summary. Its frame number joins CPU refresh phases to GPU timing and memory for the same reporting window. It separates requested span bytes, unique required bytes, holes, duplicate bytes and fallback requests, without changing span selection or update semantics. Timers inside the loop add overhead: compare two identically instrumented samples and measure ordinary FPS separately. Do not sum concurrent CPU/GPU timers. The switch is off by default; the standard launcher uses `WINMAC_METAL_SHADOW_REFRESH=spans`.

## Not copied into Metal

- D3D12 residency-priority changes, VKD3D/Proton fixes, NVIDIA and RADV paths, and DLSS/FSR scheduling use different APIs. None is proof of the cause of the local Series S slowdown. Keep current Metal residency and compare the same save fresh versus late; check lightweight and instrumented runs separately.
- Fog tile, water/LDS, shadow and ray-query fixes are candidate investigations, not bulk replacements. Verify the Mac shader ID, metadata, same-scene symptom and image correctness before importing or adapting any one. D3D12 root signatures, resource interfaces and ray queries do not imply Metal compatibility.
- RC4 says its replacements did not change versus RC3: the changed translations (418 of 1,110) are a separate count. No replacement binaries were included in this Beta change.

## Bundled replacements (87 distinct shader IDs; 176 DXIL files)

There are 87 base files (85 compute, 2 pixel), 87 wide descriptor-table variants (`heap-2097152`) and two NVIDIA-specific builds of the same tiled sun-shadow shader. None of the 176 files matches the four previously prioritized WinMac shader IDs (34fb51b8a0312e82, 922e1d0ee1e19a85, 776d835da5ffa646, 8bbcbda6008eaa37).

File identifiers are lookup keys, not timings. Common families: tiled/temporal ray-traced shadows, reflection visibility gathers, ScreenProbes ray tracing and irradiance cache, underwater masks and volumetric transmission, and decal/tile classification. “Unidentified” means the examined header did not establish a name.

| ID | Stage | Source label |
| --- | --- | --- |
| `002e93a6cc2aa355` | compute | CS_TraceShadowRays_Half |
| `02737aba304c298a` | compute | ComputeClosestDepth |
| `07c93bfb77fecebb` | compute | CS_TraceShadowRays_Full |
| `07fb4c723c4241ed` | compute | CS_CombineFacingCountWithNearPlaneContribution_neither |
| `0873f80dd84a3c5c` | compute | Unidentified in the source header |
| `08e50a381bf0a55d` | compute | RaytraceVBuffer_RayBinning_ShaderBinning_Shared |
| `0aa7934094794dbf` | compute | CS_FormulaOperation (animation graph) |
| `0e64f14fae060d04` | compute | CS_TraceShadowRays_Quarter |
| `0f9382de73901605` | compute | ScreenProbes_TraceRays_BVH_Shared_ShaderBinning |
| `0fa0a1fcb90a8d21` | compute | RaytraceVBuffer_ShaderBinning |
| `1250dc0656b3c091` | compute | RTShadowTrace32TemporalHQ_Tiled |
| `136986812880cead` | compute | CS_GatherDensityAreaForReadBack |
| `17829ac71aab4e8d` | compute | CS_RTDistantShadowTraceTemporalUpsample4X32_Tiled |
| `191ecaed66eea3b1` | compute | CS_ShadowRenderTiledCascades_9945271c_Wrapped |
| `1aa247ed3653b616` | compute | water_shading:CS_TransmissionVolumetrics_GenerateTiles |
| `1f1fbd86759b3da2` | compute | CS_ProjDecalReduceClassification_Scalarized |
| `221925bf9ed4e06e` | compute | RTShadowTrace32TemporalHQ_OneOver8RPP_TiledFarOnly |
| `22f3f0f74693bff9` | compute | RTShadowTrace32TemporalHQ_OneOver4RPP_TiledFarOnly |
| `2561af9577c47289` | compute | ptfx_CS_lightAtlas_Sprite_7939318e_Wrapped |
| `306e8053bb5c7b83` | compute | ScreenProbes_TraceRays_RayBinning_BVH_Shared_ShaderBinning_WithFar |
| `32ed072b9f845048` | compute | LaserLightShadowRaytracing |
| `3592426e3e9142d8` | compute | Primary_GatherVBuffer_WithFar |
| `36f04a4ed0ad1d9b` | compute | GatherAlphaVBuffer_WithFar |
| `381ef16494cc782d` | compute | RaytraceVBuffer_ShaderBinning_WithFar |
| `3adb6fc86da11a5b` | compute | ScreenProbes_TraceRays_RayBinning_BVH_Shared_ShaderBinning |
| `3d121c93c7f9a057` | compute | GatherAlphaVBuffer |
| `41d9434155880e8a` | compute | RaytraceVBuffer_RayBinning_ShaderBinning_Mixed |
| `43ce3255529b200a` | compute | RTShadowTrace32TemporalHQ |
| `47c46db387f30d7e` | compute | DeferredGather_Shared_Wave32 |
| `4e816e1ef600ddcf` | compute | TraceShadowRays_Fullres |
| `51ada146938b49a2` | compute | RaytraceShadows_Shared |
| `534b3645dd344ab2` | compute | RTShadowTrace32HQ_TiledFarOnly |
| `559d9f0184e15fe3` | compute | CS_TraceShadowRays_Checkerboard |
| `5f13c9550dc4ab39` | compute | IrradianceCache_ShadowTrace |
| `645f920002a6a43f` | compute | DeferredGather_Mixed_Wave32 |
| `6871d6e4b3ac9a10` | compute | CS_TransmissionVolumetrics |
| `693d1d787d4a22eb` | compute | RTShadowTrace32TemporalHQ_OneOver4RPP_Tiled |
| `6d7fe7745ab9c6d8` | compute | RaytraceVBuffer_RayBinning_ShaderBinning_Mixed_WithFar |
| `7c1419b5888b6d38` | compute | CS_Gather_Classified_4_255b235d_Wrapped |
| `7c649c422f6208e4` | pixel | Final fullscreen composite |
| `7ec122fc9eedf367` | compute | RTShadowTrace32TemporalHQ_OneOver8RPP_Tiled |
| `813783478ebb80e6` | compute | RTShadowTrace32TemporalHQ_TiledFarOnly |
| `881646f629ed5b13` | compute | RTShadowTrace32HQFarOnly |
| `8e5d070d8d4793ea` | compute | RaytraceVBuffer_RayBinning_ShaderBinning_Shared_WithFar |
| `926c46bab3b86bd6` | compute | CS_TransmissionVolumetricsSubmerged |
| `96ccb14ef981fd85` | compute | CS_TraceShadowRays_Eighth |
| `9701445db7a7e2f9` | compute | RTShadowTrace32TemporalHQ_OneOver4RPPFarOnly |
| `9ac4b1d124bf5473` | compute | ScreenProbes_TraceRays_RayBinning_BVH_Mixed_ShaderBinning |
| `9ad3577822ed8af2` | compute | RTShadowTrace32TemporalHQ_OneOver4RPP |
| `a10179ab7eda0dc3` | compute | CS_TransmissionVolumetrics_VolumePortalsOnly |
| `a1b20bc47e3c9597` | compute | CS_RTDistantShadowTrace32_Tiled_d6296256_Wrapped |
| `a1bf269d5b19f025` | compute | CS_SortRayTiles |
| `a41f0b553a07e79d` | compute | RTShadowTrace32TemporalHQ_OneOver2RPP_TiledFarOnly |
| `a74a0746279f960d` | compute | IrradianceCache_GatherVBuffer |
| `a96bb7e19625fc8d` | compute | RTShadowTrace32TemporalHQ_OneOver2RPPFarOnly |
| `aeb93e0888250bd3` | compute | Primary_GatherVBuffer |
| `afeea48bbb9913ad` | compute | CS_RTDistantShadowTraceLeakPlugTemporalUpsample4X32_Tiled |
| `b0f711280e298008` | compute | RTDistantLODLightShadow |
| `b1e1f8b58b12a8bb` | compute | RTShadowTrace32TemporalHQFarOnly |
| `b1eb5db361c10621` | compute | Unidentified in the source header |
| `b58eb3ca6ee46427` | compute | IrradianceCache_GatherVBuffer_WithFar |
| `b8f3f7979d6bbc50` | compute | CS_WriteRasterClassificationResults_71bbdf9d_Wrapped |
| `b96880482a17f632` | compute | CS_ProjDecalReduceClassification_Vectorized |
| `be1e7049f0bd75d0` | compute | DeferredGather_Shared |
| `be59cd593738e557` | compute | PPR_Raytrace |
| `c07823591d4c66c0` | compute | Unidentified in the source header |
| `c2d3fdeffa839418` | compute | RTShadowTrace32TemporalHQ_OneOver2RPP |
| `c3f65a5eb6b8cbb3` | pixel | Unidentified in the source header |
| `c4183d3cbee28e8e` | compute | CS_ProjDecalResolve_Vectorized |
| `c44697c4f620d86e` | compute | DeferredGather_Mixed |
| `ca91c1392fd098a4` | compute | ScreenProbes_TraceRays_BVH_Shared_ShaderBinning_WithFar |
| `caf96a3229145fa6` | compute | CollisionRaytraced |
| `d3c330847c597f3c` | compute | CS_ClassifyTilesOptimised_v2 |
| `d50c03da6d935d87` | compute | RTShadowTrace32TemporalHQ_OneOver8RPP |
| `d5f6125b52723fc9` | compute | ScreenProbes_TraceRays_BVH_Mixed_ShaderBinning_WithFar |
| `d72397c79be4bd1a` | compute | CS_CombineFacingCountWithNearPlaneContribution_neither_BoundsCheck |
| `dbdbf36298727135` | compute | TraceShadowRays_FullAdaptive |
| `e4a9f58e3acfcf7b` | compute | CS_ProjDecalResolve_Scalarized |
| `e8c962358d862e3f` | compute | CS_RTDistantShadowTraceLeakPlug32_Tiled_d6296256_Wrapped |
| `e9c39e7efe3c508d` | compute | RTShadowTrace32HQ |
| `ecbdc68c0c21db6f` | compute | CS_ClassifyTilesOptimised_v2 (bounds check) |
| `f22a76fcb967ee59` | compute | ScreenProbes_TraceRays_RayBinning_BVH_Mixed_ShaderBinning_WithFar |
| `f607780aa8e502d0` | compute | IrradianceCache_ShadowTrace_WithFar |
| `f656e96a62bb116b` | compute | RTShadowTrace32TemporalHQ_OneOver8RPPFarOnly |
| `f76abe011ea678b3` | compute | ScreenProbes_TraceRays_BVH_Mixed_ShaderBinning |
| `fb515ca95d694c18` | compute | RTShadowTrace32HQ_Tiled |
| `ffd9788ba9fec033` | compute | RTShadowTrace32TemporalHQ_OneOver2RPP_Tiled |

## Local full-pack trial

The local Beta launcher `Series S - LARP all shaders.command` opts into all 87 IDs from the unpacked Downloads folder, ray-traced paths and the normal ×2 frame generation. No shader assets are copied into this repository. A replacement is attempted only when its stage and WinMac's binding interface match; if Metal fails to build the resulting pipeline, it retries the original translation. A program whose original translation is missing still cannot be substituted on this path. An accepted pipeline does not prove visual correctness.

`WINMAC_METAL_PROTECT_TARGETS=1` reserves extra headroom below the normal Metal governor target for upcoming render/depth allocations. It is bounded by the current alias-heap size (256–768 MiB, capped at 1/16 of the working budget); live heaps are already in Apple's device total. Reclaiming targets still uses the existing lifetime rules; additional reclaim skips referenced textures and returns empty heaps through the stock bridge. No purgeable state, graphics settings, or GPU ordering changes are involved. This is a headroom policy, not WDDM residency priority.

First cold all-pack trial: the last five-second frame summary was around 10:02:42 UTC; the title's next reported exception, around 10:03:13, was the same deliberate null write documented as its 30-second watchdog in RC4. Shader compilation was still active; the cause of the no-frame interval has not been established. The crash collector subsequently faulted in Wine's dbghelp. Preserve the warmed cache and retry the same flags before narrowing the package or disabling watchdog protection. The launcher also accepts `memory-only` for a control: reserve on, stock shaders and lighting, separate log.

### Follow-up: where the observed long frames came from

The `memory-only` run yielded 100 frame-summary windows after the first 720p → 1080p dispatch, with a median of 21.34 real FPS. It did not reproduce the all-pack crash. It did have multi-second gaps: at 10:10:02 UTC, the five-second summary reported 5.51 real FPS, a worst interval of 5,121 ms, 660 pending-pipeline skips, and zero GPU errors. The aggregate GPU timer (32.3 ms/frame) and host present time (1.66 ms/frame) do not explain that no-frame interval on their own. Look at pipeline/scene progress before blaming frame generation for this class of stall.

The highest sampled device allocation was 11,783 MiB and the lowest sampled reclaim threshold was 16,521 MiB. The new reserve was present but no extra pressure-driven eviction pass ran in this session; this run cannot establish whether the reserve improves late FPS.

For the Adaptive deadline experiment, compare two runs with the same shader pack and camera and already-warm caches. Log real and generated presentation separately (the HUD alone isn't sufficient), real-frame p95/p99, late generated drops, and queue time. Keep the watchdog and stock rendering path as controls. A scheduling or offscreen test establishes order and buffer safety, not physical input-to-display latency.

### Local Beta follow-up: real frame takes priority over late synthesis

The Adaptive bridge submits the mandatory real image and history work first. Optional inserts use their remaining time budget, and a delayed GPU insert or secondary drawable cannot hold the reserved real surface indefinitely. An on-time insert can still be shown before the real frame. Late submitted work remains ordered and stays alive until its completion, including during shutdown. The ordinary ×2 synthesis path is unchanged. This does not guarantee physical scanout time or remove GPU contention from an already submitted insert.

Offscreen native M5 tests exercise delayed GPU completion, on-time insert and exact BGRA, slow optional drawable, and safe shutdown. The existing Adaptive S and Native 1080p X Beta launchers use a persistent private Beta bridge rather than a deleted temporary directory. The G6 Beta (S) desktop launcher remains the separate full LARP package with stock ×2. No game benchmark or GitHub change was made in this follow-up.

Next candidates from the independent review: cache already-derived shader binding metadata on exact cache hits before redesigning conversion; test per-key single-flight in the Metal converter; measure lossless render-target compression only in a structurally fixed-format resource class. Do not globally strip pixel-format view support. At the current limit of two inserted frames per real frame, 60 displayed FPS needs at least 20 real FPS, and may need more when late inserts are dropped. Keep actual 1920×1080 internal separate from 1080p output scaled to Retina.

### Current local launch configuration

Both Series profiles now go through Beta's shared `Start.command`, with one executable, one durable bridge, the full LARP package, the Metal reserve policy, Retina and stock MetalFX ×2. Adaptive 60 is explicitly disabled in this shared launcher: its tested new deadline code is present in the bridge but is not active in stock ×2. The G6 Beta (S) desktop shortcut still opens Series S. The existing Series X launcher now opens the same build with the local native 1080p route and LARP. Side-effect-free `--check` passed for both profiles, including with conflicting inherited shell flags; gameplay with the combined configuration has not been verified.
