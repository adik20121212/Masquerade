# Ray-traced lighting from the title's own programs alone, with no replacement shaders: the console's BVH builder
# runs on the Mac and the title's ray programs walk its structures as translated compute. No Metal ray queries, and
# nothing from shaders/replace or WINMAC_SHADER_REPLACE_DIR is read. Not run by itself: play-main-mac.sh reads it in
# rays.sh's place with RAYS=compute, on the native Metal backend (WINMAC_GPU=metal, as repro-native.sh and
# play-logged.sh start it):
#   RAYS=compute tools/macos/repro-native.sh <the title's executable>
# It uses play-main-mac.sh's d(): any switch set before the launcher wins. WINMAC_METAL_RT and WINMAC_SHADER_REPLACE
# belong to the hardware mode (rays.sh) and are said on stderr if set.
#  - WINMAC_BVH_BUILDER=1: the title's structure builder runs its own programs (crates/winmac-gpu/src/pipeline/builder.rs).
#  - WINMAC_STRUCTURE_VIEWS=1: a structure's view gives the walking programs the structure's address; without it every
#    ray misses.
#  - WINMAC_BVH_BRANCH=2: the walk's node tests branch on the node's kind (the same result, less GPU time).
#  - WINMAC_RAY_SKIP=0, and the two stand-ins for rays that never hit (WINMAC_AMBIENT, WINMAC_ALPHA_LIGHT) empty, as
#    in rays.sh: the ray passes run and their light is the title's.
# The title keeps its own quality settings and output size (its saved settings); the F10 menu stays, as it holds
# WinMac's own options only.
d WINMAC_BVH_BUILDER 1
d WINMAC_STRUCTURE_VIEWS 1
d WINMAC_BVH_BRANCH 2
d WINMAC_RAY_SKIP 0
d WINMAC_AMBIENT ''
d WINMAC_ALPHA_LIGHT ''
for v in WINMAC_METAL_RT WINMAC_SHADER_REPLACE; do
  eval "[ -n \"\${$v:-}\" ]" && echo "rays-compute.sh: $v is set: this is not the compute mode alone (unset it, or drop RAYS=compute for rays.sh's mode)" >&2
done
:
