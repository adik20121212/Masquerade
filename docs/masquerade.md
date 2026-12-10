# Masquerade: frame presentation

Masquerade is a modified build of [sahib453/WinMac](https://github.com/sahib453/WinMac), based on [3dda229](https://github.com/sahib453/WinMac/commit/3dda22994ee76490dfd13c82a38aae094c140c37). Changes recorded 10 December 2026. The original [license](../LICENSE), [attribution](../NOTICE), setup instructions and supported-title requirements remain in place. The presentation approach was informed by [MacBox GDK's separate present worker](https://github.com/srt54558/macbox-gdk/blob/101846bea0a18ceb9826917634043ddbacc2aa2a/tools/macos/metal-bridge.sh#L2907-L2975).

## What changes on screen

There is no separate Masquerade window or new overlay. The title still appears in the usual WinMac game window with its existing HUD, menus and filters. The modified path changes how eligible generated/real frame pairs reach the display, not the scene resolution, textures or lighting. The tested Series S configuration used a 1280×720 scene, MetalFX Temporal output at 1920×1080 and a 3008×1632 Retina drawable. Retina dimensions depend on the window and display.

## Controls

All local changes are opt-in; launching without the new variables keeps the prior behavior.

| Setting | Effect |
| --- | --- |
| `WINMAC_ASYNC_PRESENT=1` | Acquires the screen surfaces for eligible MetalFX frame pairs on a separate serial worker. The queue is bounded to one pair; the next present may still wait if the previous pair is using the staging textures. |
| `WINMAC_FG_PACING=balanced` | Requests a real-frame spacing of 50% of the smoothed prior interval, clamped to 4–30 ms. Default is 35%, clamped to 4–14 ms. This may trade input responsiveness for more even spacing; it is not a guarantee about scanout timing. |
| `WINMAC_METAL_DISPLAY_SYNC=0` | Existing WinMac switch to disable VSync. It is not required for the new worker. Tearing is possible. |
| `WINMAC_METAL_TIMELINE=1` | Existing diagnostic trace for slow intervals between calls to submit a frame. Combine it with the new worker statistics to see where the caller waits. |

Example: enable the two Masquerade changes, leaving VSync at its default.

```sh
WINMAC_ASYNC_PRESENT=1 WINMAC_FG_PACING=balanced \
  tools/macos/repro-native.sh "/absolute/path/to/an-owned-title.exe"
```

For a diagnostic run, add `WINMAC_METAL_TIMELINE=1`. Add `WINMAC_METAL_DISPLAY_SYNC=0` only if you want to test VSync separately. To roll back, start with both Masquerade variables unset or set `WINMAC_ASYNC_PRESENT=0` and unset `WINMAC_FG_PACING`. No rebuild is needed to switch modes after setup.

## Verification and limits

- The native Metal bridge and Wine-facing stub were rebuilt. On an M5 Pro, the synthetic test checked queue depth, frame order, matching BGRA pixels, unavailable surfaces, resizing, real-only presentation and shutdown. Under an artificially blocked drawable, the next GPU submission could complete.
- A live launch confirmed the worker was active. It may still leave backpressure at the next present and adds staging textures plus display copies. See the short in-game comparison below.
- `worker_drawable_ms` and `submit_backpressure_ms` are totals over logged batches of frame pairs, not input latency. `timeline SLOW FRAME` identifies a gap at entry to `present()`, not an interval measured at the screen.
- Compare the same warmed scene, keeping resolution, display mode, VSync and generated-frame settings fixed. Use the measured interval of engine-rendered frames separately from the display rate with generated frames. Use actual presentation timestamps or an external button-to-screen measurement for latency.

Run the native regression from the repository root: `bash tools/macos/tests/async-present.sh`. This repository ships no title executables, assets, saves, private configuration, build artifacts or play-session logs.

## In-game comparison (10 December 2026)

Short, stationary Series S scene on an M5 Pro: 1280×720 internal, 1920×1080 MetalFX output, 3008×1632 Retina drawable. Both runs used balanced pacing, VSync off and timeline logging. Only the async-worker setting changed between runs A and B; frame generation was toggled separately in run A.

| Mode | Real FPS (median; range) | Time in `present()` (median) |
| --- | ---: | ---: |
| A · Frame generation on, original queue | 19.2 (18.1–20.1) | 38.45 ms |
| A · Frame generation off | 27.0 (25.1–27.9) | 0.12 ms |
| A · Frame generation back on, original queue | 19.0 (18.2–19.4) | 39.46 ms |
| B · Frame generation on, separate worker | 23.1 (21.5–23.9) | 10.61 ms |

Each row summarizes three to six full five-second telemetry windows. The first window after enabling generation in B was excluded because it also contained frames from before the toggle. In B, the producer still waited about 9–14 ms per pair on average across the six complete 120-pair worker batches. Those batches reported zero missed pairs.

With generation enabled, the separate worker improved real FPS by about 20% versus the first A window group in this sample. Disabling generation still yielded the highest real FPS. These are short runs in one scene, not a guarantee of stable 30 FPS or a screen-latency measurement. The worker moves work outside the caller's `present()` timing, and its display copies are not included in the bridge's GPU summary. The results do not establish GPU fence idle time or button-to-screen latency.
