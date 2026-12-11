#!/bin/sh
# Local Beta preflight; call from the same Aqua context that starts Wine.
# Checks existing display access only. Does not launch or restart anything.
exec /usr/bin/python3 -I -S - <<'PY'
import os
import re
import subprocess
import sys

DISPLAY_PROBE = """
import ctypes as c
cg = c.CDLL('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
cg.CGGetActiveDisplayList.argtypes = (
    c.c_uint32, c.POINTER(c.c_uint32), c.POINTER(c.c_uint32))
cg.CGGetActiveDisplayList.restype = c.c_int32
cg.CGMainDisplayID.argtypes = ()
cg.CGMainDisplayID.restype = c.c_uint32
for fn, typ in (
    (cg.CGDisplayIsActive, c.c_uint32),
    (cg.CGDisplayPixelsWide, c.c_size_t),
    (cg.CGDisplayPixelsHigh, c.c_size_t),
):
    fn.argtypes = (c.c_uint32,)
    fn.restype = typ
count = c.c_uint32()
ids = (c.c_uint32 * 16)()
if cg.CGGetActiveDisplayList(len(ids), ids, c.byref(count)) == 0:
    display = cg.CGMainDisplayID()
    if display and display in ids[:count.value] and cg.CGDisplayIsActive(display):
        print(f'{cg.CGDisplayPixelsWide(display)}x{cg.CGDisplayPixelsHigh(display)}')
"""

def read(args, timeout):
    return subprocess.run(args, check=True, text=True, capture_output=True, timeout=timeout).stdout.strip()

def check(uid, output):
    user = str(uid)
    if not uid or output(('/usr/bin/stat', '-f', '%u', '/dev/console'), 1) != user:
        raise RuntimeError('the launcher is not the logged-in console user')
    if output(('/bin/launchctl', 'managername'), 1) != 'Aqua' or (
        output(('/bin/launchctl', 'manageruid'), 1) != user
    ):
        raise RuntimeError('the launcher is not in its console user’s Aqua session')
    pixels = output((sys.executable, '-I', '-S', '-c', DISPLAY_PROBE), 3)
    if not re.fullmatch(r'[1-9][0-9]*x[1-9][0-9]*', pixels):
        raise RuntimeError('WindowServer did not report a usable active display')
    return pixels

if __name__ == '__main__':
    try:
        pixels = check(os.getuid(), read)
    except RuntimeError as error:
        print(f'WinMac Beta: desktop check failed: {error}. Wine not started.', file=sys.stderr)
        sys.exit(69)
    except subprocess.TimeoutExpired:
        print('WinMac Beta: desktop check timed out. Wine not started.', file=sys.stderr)
        sys.exit(69)
    except (OSError, subprocess.CalledProcessError):
        print('WinMac Beta: desktop check could not query macOS. Wine not started.', file=sys.stderr)
        sys.exit(69)
    print(f'WinMac Beta: Aqua desktop ready, active display {pixels}.')
PY
