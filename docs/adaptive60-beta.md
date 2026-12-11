# Adaptive 60 (experimental beta)

This mode targets 60 **displayed** frames per second without reporting them as
real game FPS. Unlike the normal single-insert MetalFX path, the Beta renderer
can insert zero, one, or two motion-warped pictures before a real frame in a
presentation pair. On history reset it presents real frames only. No duplicate
frames are deliberately submitted to reach the target. The experimental
scheduler is bounded to one in-flight pair and discards late slots. It does
not guarantee 60 at every render rate or on every display.

Build the executable and native Metal bridge from this branch as described in
[Reproduce](REPRODUCE.md). Start the Series S profile with:

```sh
WINMAC_CONSOLE=series-s WINMAC_FG_ADAPTIVE60=1 \
WINMAC_ASYNC_PRESENT=1 WINMAC_METAL_DISPLAY_SYNC=0 \
  tools/macos/repro-native.sh "/path/to/your-own/title.exe"
```

Keep Frame Generation enabled and the upscaler set to MetalFX Temporal.
Omit `WINMAC_FG_ADAPTIVE60` to use the ordinary Frame Generation path.
Series X was not validated for this experiment. Only releases on the main
branch are considered Stable.

In one Series S play session on an M5 Pro (720p internal, 1080p MetalFX,
Retina), seven gameplay windows showed 58.8–59.9 displayed FPS. Rendered FPS
was about 24–29 in those windows. The rate was derived from drawable
presentation callbacks, which are distinct from submission counts or
physical screen/input latency. Rendering slower can still reduce displayed
FPS. Known issue: some object and text edges have visible halos, especially
with motion or disocclusion. End-to-end input latency and long-run visual
correctness have not been established.

Tests:

```sh
bash tools/macos/tests/adaptive-fg60.sh
WINMAC_FG_ADAPTIVE60=1 bash tools/macos/tests/async-present.sh
```

The offscreen test checks two distinct interpolated 1080p images on simple
motion. The presentation tests check frame order, bounded pacing, recovery
after missing surfaces and resizing, and the ordinary path. No game files,
logs, saved settings, binaries or cache contents are included. Other tracing
and shader experiments in the branch remain opt-in.
