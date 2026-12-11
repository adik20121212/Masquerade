#!/usr/bin/env python3
"""Run one local Beta diagnostic. The caller holds the launcher lock and owns settings."""
import argparse
import math
import os
from pathlib import Path
import re
import secrets
import select
import signal
import stat
import subprocess
import sys
import time

ANSI = re.compile(rb"\x1b\[[0-9;]*m")
TRACE = rb"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?Z +INFO "
DIMENSION = rb"[1-9][0-9]{0,5}"
DISPATCH = re.compile(
    TRACE + rb"winmac_gpu::list::metal: MetalFX upscaling first dispatch input=\["
    + DIMENSION + rb", " + DIMENSION + rb"\] output=\["
    + DIMENSION + rb", " + DIMENSION + rb"\](?: |$)"
)
SUMMARY = re.compile(
    TRACE + rb"winmac_gpu::metal: metal frame summary frame=([1-9][0-9]{0,19})"
    rb" fps=([0-9]{1,9}\.[0-9]{2}) frame_ms=[0-9]{1,9}\.[0-9](?: |$)"
)
SWIFT_ARRAY_FATAL = re.compile(rb"Swift/SwiftNativeNSArray\.swift:[0-9]+: Fatal error: Array index out of range")
GPU_COMMAND_FAILURE = re.compile(
    rb"winmac_metal: (?:command buffer [0-9]+|(?:fg interp|present|MetalFX temporal|MetalFX spatial) "
    rb"command buffer) failed: code -?[0-9]+, "
)
LINE_LIMIT = 8192
# CrossOver's daemon leaves fd2 inherited and normally idles for three seconds.
POST_REAP_DRAIN_SECONDS = 4.0
GRACEFUL_QUIT_SECONDS = 2.0
GRACEFUL_QUIT_GROUP_SECONDS = 5.0


class GracefulQuit:
    """One private, authenticated mailbox for a verified copied A/B title."""

    def __init__(self, run, data, command):
        copies = Path.home() / "Library" / "Application Support" / "WinMac Beta Diagnostics"
        if (not data.is_absolute() or data.name not in ("A", "B")
                or not re.fullmatch(r"pair-[a-z0-9_]{8}", data.parent.name)
                or data.parent.parent != copies or data.resolve(strict=True) != data
                or not run.is_absolute() or run.resolve(strict=True) != run):
            raise OSError("graceful quit requires a canonical private copied A/B arm and run directory")
        for path in (copies, data.parent, data, run):
            info = path.lstat()
            try:
                acl_lines = subprocess.check_output(["/bin/ls", "-lde", str(path)], timeout=.75).count(b"\n")
            except subprocess.SubprocessError as error:
                raise OSError("could not verify graceful quit directory ACL") from error
            if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o700
                    or acl_lines != 1):
                raise OSError("graceful quit requires owner-only directories without ACLs")

        def wine_path(path):
            return "Z:" + str(path).replace("/", "\\")

        if command[:2] != ["/usr/bin/env", "-i"]:
            raise OSError("graceful quit requires an explicit clean diagnostic child environment")
        env = {}
        for a in command[2:]:
            item = re.fullmatch(r"([A-Za-z_][A-Za-z_0-9]*)=(.*)", a)
            if not item:
                break
            key, value = item.groups()
            if key.startswith("WINMAC_DIAG_QUIT_") or (key in ("WINMAC_PERF_AB", "WINMAC_DATA_DIR") and key in env):
                raise OSError("ambiguous graceful quit diagnostic environment")
            env[key] = value
        if env.get("WINMAC_PERF_AB") != "1" or env.get("WINMAC_DATA_DIR") != wine_path(data):
            raise OSError("graceful quit child is not bound to the selected copied A/B arm")

        self.nonce = secrets.token_hex(32)
        self.prefix = f"winmac beta diagnostic quit v1 {self.nonce} ".encode()
        self.stage = "waiting"
        self.path = run / "quit-control"
        self.path.mkdir(mode=0o700)
        self.command = command[:2] + [
            "WINMAC_DIAG_QUIT_DIR=" + wine_path(self.path),
            "WINMAC_DIAG_QUIT_NONCE=" + self.nonce,
            "WINMAC_DIAG_QUIT_DATA=" + wine_path(data),
        ] + command[2:]

    def observe(self, line):
        if not line.startswith(self.prefix):
            return
        marker = line[len(self.prefix):]
        transition = {("waiting", b"ready"): "ready",
                      ("requested", b"accepted"): "accepted",
                      ("accepted", b"suspended"): "suspended",
                      ("accepted", b"timeout"): "timeout"}
        self.stage = transition.get((self.stage, marker), self.stage)

    def request(self):
        if self.stage != "ready":
            return False
        dirfd = os.open(self.path, os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            info = os.fstat(dirfd)
            if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
                raise OSError("graceful quit mailbox owner or permissions changed")
            fd = os.open(".request-next", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                         0o600, dir_fd=dirfd)
            try:
                with os.fdopen(fd, "wb", buffering=0) as request:
                    append(request, f"winmac-beta-quit-v1\n{self.nonce}\n".encode())
                # Publish atomically and refuse to replace any existing request.
                os.link(".request-next", "request", src_dir_fd=dirfd, dst_dir_fd=dirfd, follow_symlinks=False)
            finally:
                os.unlink(".request-next", dir_fd=dirfd)
        finally:
            os.close(dirfd)
        self.stage = "requested"
        return True


class Observe:
    def __init__(self, quit_mailbox=None):
        self.line = b""
        self.first_3d = self.last_frame = None
        self.windows = 0
        self.last_frame_id = 0
        self.stop = None
        self.quit_mailbox = quit_mailbox

    def feed(self, data):
        lines = data.split(b"\n")
        for part in lines[:-1]:
            self.inspect(self.line + part[:LINE_LIMIT - len(self.line)])
            self.line = b""
        self.line += lines[-1][:LINE_LIMIT - len(self.line)]

    def finalize_partial(self):
        if self.line:
            self.inspect(self.line, complete=False)
            self.line = b""

    def inspect(self, line, complete=True):
        if self.stop is not None:
            return  # Retain the earliest fault if several lines arrived together.
        line = ANSI.sub(b"", line).rstrip(b"\r")
        if complete and self.quit_mailbox is not None:
            self.quit_mailbox.observe(line)
        if complete and self.first_3d is None and DISPATCH.match(line):
            self.first_3d = self.last_frame = time.monotonic()
        if complete and self.first_3d is not None:
            summary = SUMMARY.match(line)
            if summary and float(summary[2]) > 0:
                frame_id = int(summary[1])
                if frame_id > self.last_frame_id:
                    self.last_frame_id = frame_id
                    self.last_frame = time.monotonic()
                    self.windows += 1
        # "no frame for ... dump ...": an observation, not a fatal signal.
        # Keep both diagnostic stack dumps and let the stall deadline decide.
        phase = "startup" if self.first_3d is None else "3d"
        if line.startswith(b"WinMac: unhandled exception"):
            self.stop = (70, phase + "-unhandled-exception")
        elif SWIFT_ARRAY_FATAL.fullmatch(line):
            self.stop = (70, phase + "-swift-array-bounds")
        elif GPU_COMMAND_FAILURE.match(line):
            # A recovery victim still warrants a stop, but is not the faulting command.
            victim = (b"kIOGPUCommandBufferCallbackErrorInnocentVictim" in line
                      or b"Discarded (victim of GPU error/recovery)" in line)
            self.stop = (70, phase + ("-gpu-command-discarded" if victim else "-gpu-command-failed"))


def open_log(path):
    """Only a regular, private run log; never follow a log symlink."""
    dirfd = os.open(os.fspath(path.parent), os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(dirfd)
        if info.st_uid != os.getuid() or (info.st_mode & 0o077):
            raise OSError("diagnostic log directory must be private and owned by this user")
        fd = os.open(path.name, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK,
                     0o600, dir_fd=dirfd)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1 or info.st_mode & 0o077:
                raise OSError("diagnostic log must be a private regular file with one link")
            return os.fdopen(fd, "ab", buffering=0)
        except BaseException:
            os.close(fd)
            raise
    finally:
        os.close(dirfd)


def append(log, data):
    remaining = memoryview(data)
    while remaining:
        written = log.write(remaining)
        if not written:
            raise OSError("could not write diagnostic log")
        remaining = remaining[written:]


WINDOWSERVER_PATH = "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"
WINDOWSERVER_BIRTH = re.compile(r"[A-Z][a-z]{2} [A-Z][a-z]{2} [0-9]{1,2} [0-9]{2}:[0-9]{2}:[0-9]{2} [0-9]{4}")


def parse_windowserver_identity(output):
    matches = []
    for line in output.splitlines():
        fields = line.split()
        if fields and fields[-1] == WINDOWSERVER_PATH and len(fields) == 7:
            birth = " ".join(fields[1:6])
            if re.fullmatch(r"[1-9][0-9]*", fields[0]) and WINDOWSERVER_BIRTH.fullmatch(birth):
                matches.append((int(fields[0]), birth))
    if len(matches) != 1:
        raise ValueError("expected exactly one WindowServer identity")
    return matches[0]


def windowserver_identity():
    # No Quartz/AppKit, window queries or screen-access permissions; only PID and birth.
    ps = subprocess.run(
        ["/bin/ps", "-axww", "-o", "pid=,lstart=,comm="],
        env={"LC_ALL": "C", "TZ": "UTC"}, capture_output=True, text=True,
        errors="replace", timeout=.75, check=True,
    )
    return parse_windowserver_identity(ps.stdout)


class DesktopGuard:
    """Check the compositor's identity at low cadence; this is not a GUI heartbeat."""

    def __init__(self, probe=windowserver_identity, interval=2.0):
        self.probe, self.interval = probe, interval
        self.identity = self.failure = None
        self.next_probe = 0.0

    def check(self, note, *, force=False):
        if self.failure is not None:
            return self.failure
        if not force and time.monotonic() < self.next_probe:
            return None
        try:
            identity = self.probe()
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            self.failure = "desktop-identity-unavailable"
            note("WindowServer identity unavailable (" + type(error).__name__ + ")")
            return self.failure
        self.next_probe = time.monotonic() + self.interval
        if self.identity is None:
            self.identity = identity
            note(f"WindowServer initial pid={identity[0]} birth_utc={identity[1]} checked_unix={int(time.time())}")
        elif identity != self.identity:
            self.failure = "desktop-windowserver-changed"
            note(f"WindowServer identity changed: old_pid={self.identity[0]} old_birth_utc={self.identity[1]} "
                 f"new_pid={identity[0]} new_birth_utc={identity[1]}")
        return self.failure


class Child:
    """Do not reap the session leader until all group signals are done."""
    def __init__(self, command, log, quit_mailbox=None):
        self.log = log
        self.kq = select.kqueue()
        try:
            self.p = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                      start_new_session=True)
        except BaseException:
            self.kq.close()
            raise
        self.exited = self.output_eof = False
        self.obs = Observe(quit_mailbox)

    def register(self):
        fd = self.p.stdout.fileno()
        os.set_blocking(fd, False)
        self.kq.control([select.kevent(fd, filter=select.KQ_FILTER_READ, flags=select.KQ_EV_ADD)], 0)
        try:
            self.kq.control([select.kevent(self.p.pid, filter=select.KQ_FILTER_PROC,
                                           flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                                           fflags=select.KQ_NOTE_EXIT)], 0)
        except ProcessLookupError:
            self.exited = True

    def pump(self, timeout):
        for event in self.kq.control(None, 2, max(0, timeout)):
            if event.filter == select.KQ_FILTER_PROC:
                self.exited = True
            elif event.filter == select.KQ_FILTER_READ:
                try:
                    block = os.read(self.p.stdout.fileno(), 65536)
                except BlockingIOError:
                    continue
                if block:
                    append(self.log, block)
                    self.obs.feed(block)
                else:
                    self.obs.finalize_partial()
                    self.output_eof = True
                    self.kq.control([select.kevent(event.ident, filter=select.KQ_FILTER_READ,
                                                   flags=select.KQ_EV_DELETE)], 0)

    def note(self, text):
        append(self.log, ("\n[supervisor] " + text + "\n").encode())

    def attached_group_active(self):
        # Darwin may keep a zombie leader in the group until wait(). Exclude
        # zombies; never enumerate by exe name or act on a Wine server/prefix.
        ps = subprocess.run(["/bin/ps", "-axo", "pgid=,state="],
                            capture_output=True, text=True, timeout=.35, check=True)
        return any(fields[0] == str(self.p.pid) and not fields[1].startswith("Z")
                   for line in ps.stdout.splitlines() if len(fields := line.split()) == 2)

    def stop_group(self, signum):
        name = signal.Signals(signum).name
        # The worker created a new session, and still owns its unreaped leader.
        # Do not signal after Popen.wait() frees the leader PID.
        if self.p.returncode is not None:
            raise OSError("cannot signal a reaped process group")
        try:
            os.killpg(self.p.pid, signum)
        except (ProcessLookupError, PermissionError) as error:
            # Darwin can reject a group signal while a Wine child is exiting.
            # Neither ESRCH nor EPERM proves absence. Settle, then inventory the
            # group independently; do not retry a rejected group signal.
            self.note(f"killpg({name}) errno={error.errno}; verifying owned group")
        else:
            self.note("sent " + name + " to owned child group")

    def finish(self, term_grace, kill_grace, drain=True):
        def note_or_ignore(text):
            try:
                self.note(text)
            except OSError:
                pass

        def active():
            try:
                return self.attached_group_active()
            except (OSError, subprocess.SubprocessError) as error:
                note_or_ignore("ps(owned process group) failed: " + str(error))
                raise

        def settle(seconds):
            until = time.monotonic() + seconds
            while time.monotonic() < until:
                if self.exited and self.output_eof and not active():
                    break
                remaining = max(0, until - time.monotonic())
                if not drain:
                    time.sleep(remaining)
                    break
                try:
                    self.pump(min(.1, remaining))
                except OSError as error:
                    note_or_ignore("kevent/read(output drain) failed: " + str(error))
                    break

        try:
            if active():
                self.stop_group(signal.SIGTERM)
                settle(term_grace)
                if active():
                    self.stop_group(signal.SIGKILL)
                    settle(kill_grace)
            elif drain and not self.output_eof:
                settle(min(.15, kill_grace))
            # A clean verdict also requires the direct child reaped, and
            # supervise() separately requires the output pipe's EOF.
            if active():
                raise OSError("owned group still active after bounded stop")
            try:
                rc = self.p.wait(timeout=kill_grace)
            except (OSError, subprocess.SubprocessError) as error:
                note_or_ignore("wait(owned child) failed: " + str(error))
                raise
            # We no longer own the reaped PID. Drain inherited stderr briefly
            # but never signal, wait on, or scan for detached processes.
            if drain and not self.output_eof:
                note_or_ignore("waiting for inherited output EOF after owned child reap")
                until = time.monotonic() + POST_REAP_DRAIN_SECONDS
                while not self.output_eof:
                    remaining = until - time.monotonic()
                    if remaining <= 0:
                        break
                    try:
                        self.pump(min(.1, remaining))
                    except OSError as error:
                        note_or_ignore("kevent/read(post-reap drain) failed: " + str(error))
                        break
                if self.output_eof:
                    note_or_ignore("output EOF verified after owned child reap")
                else:
                    note_or_ignore("output EOF still unverified after bounded post-reap drain")
            return rc
        except (OSError, subprocess.SubprocessError) as error:
            note_or_ignore("cleanup-pending: " + str(error))
            # No fallback kill with uncertain group membership. Reap only an
            # already-exited direct child, and retain the unverified verdict.
            if self.exited:
                try:
                    self.p.wait(timeout=kill_grace)
                except (OSError, subprocess.SubprocessError) as wait_error:
                    note_or_ignore("wait(owned child) failed: " + str(wait_error))
            return None
        finally:
            # A detached writer can keep the pipe open after the owned group exits.
            # Inspect retained bytes only for fatal evidence; no unbounded wait.
            self.obs.finalize_partial()
            self.kq.close()
            self.p.stdout.close()


def supervise(command, log, args, desktop=None):
    received = 0

    def cancelled(sig, _):
        nonlocal received
        received = received or sig

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, cancelled)

    if desktop is None:
        desktop = DesktopGuard()

    def note(text):
        append(log, ("\n[supervisor] " + text + "\n").encode())

    # The launcher wrote durable pending before we started. Emit the initial
    # identity before starting Wine; no child may start without a usable reading.
    initial_failure = desktop.check(note, force=True)
    if initial_failure:
        note(f"finished reason={initial_failure} status=70 child_status=-1 observed_3d_windows=0 seen_3d=0")
        return 70
    if received:
        result = 128 + received
        note(f"finished reason=received-signal-{received} status={result} child_status=-1 observed_3d_windows=0 seen_3d=0")
        return result

    quit_mailbox = None
    if (quit_data := getattr(args, "graceful_quit_data", None)) is not None:
        quit_mailbox = GracefulQuit(args.log.parent, quit_data, command)
        command = quit_mailbox.command
        # Opening/validating the mailbox is extra preflight I/O. Never launch
        # under an identity older than that work or miss a cancellation in it.
        preflight_failure = desktop.check(note, force=True)
        if preflight_failure:
            note(f"finished reason={preflight_failure} status=70 child_status=-1 observed_3d_windows=0 seen_3d=0")
            return 70
        if received:
            result = 128 + received
            note(f"finished reason=received-signal-{received} status={result} child_status=-1 observed_3d_windows=0 seen_3d=0")
            return result
    begin = time.monotonic()
    child = Child(command, log) if quit_mailbox is None else Child(command, log, quit_mailbox)
    result, reason, drain = None, "child-exit", True
    try:
        child.register()
        while True:
            now = time.monotonic()
            if child.obs.stop:
                result, reason = child.obs.stop
                break
            desktop_failure = desktop.check(child.note)
            if desktop_failure:
                result, reason = 70, desktop_failure
                break
            if received:
                result, reason = 128 + received, f"received-signal-{received}"
                break
            if child.exited:
                # Drain the exit tail before deciding whether a watchdog fired.
                until = now + .15
                while not child.output_eof and time.monotonic() < until:
                    child.pump(max(0, until - time.monotonic()))
                if child.obs.stop:
                    result, reason = child.obs.stop
                break
            if child.obs.first_3d is None:
                deadline, reached = begin + args.startup_seconds, "startup-deadline"
            else:
                deadline, reached = min((child.obs.first_3d + args.run_seconds, "run-deadline"),
                                        (child.obs.last_frame + args.stall_seconds, "3d-stall"))
            if now >= deadline:
                if reached == "run-deadline" and child.obs.windows:
                    result, reason = 0, "planned-capture-complete"
                elif reached == "run-deadline":
                    result, reason = 124, "run-deadline-without-3d-window"
                else:
                    result, reason = 124, reached
                break
            child.pump(min(.1, deadline - now))
        child.note("exiting reason=" + reason)
        if reason == "planned-capture-complete" and quit_mailbox is not None and quit_mailbox.stage == "ready":
            desktop_failure = desktop.check(child.note, force=True)
            if child.obs.stop or desktop_failure:
                result, reason = child.obs.stop or (70, desktop_failure)
            elif received:
                result, reason = 128 + received, f"received-signal-{received}"
            elif not child.exited:
                try:
                    quit_requested = quit_mailbox.request()
                except OSError as error:
                    child.note("graceful quit request unavailable; using ordinary stop (" + type(error).__name__ + ")")
                    quit_requested = False
                if quit_requested:
                    child.note("graceful quit requested")
                    requested_at = time.monotonic()
                    while True:
                        desktop_failure = desktop.check(child.note)
                        if child.obs.stop or desktop_failure:
                            result, reason = child.obs.stop or (70, desktop_failure)
                            break
                        if received:
                            result, reason = 128 + received, f"received-signal-{received}"
                            break
                        # A verified suspend and a leader exit can precede an
                        # attached Wine helper; only then allow extra quiet drain.
                        budget = (GRACEFUL_QUIT_GROUP_SECONDS
                                  if child.exited and quit_mailbox.stage == "suspended"
                                  else GRACEFUL_QUIT_SECONDS)
                        until = requested_at + budget
                        remaining = until - time.monotonic()
                        if remaining <= 0:
                            child.note("graceful quit grace expired; using ordinary stop")
                            break
                        if child.exited:
                            # The guest may exit shortly ahead of an attached
                            # Wine helper. Give that owned group the remaining
                            # grace, but do not wait on a detached writer here.
                            try:
                                if not child.attached_group_active():
                                    break
                            except (OSError, subprocess.SubprocessError):
                                child.note("graceful quit group could not be verified; using ordinary stop")
                                break
                        child.pump(min(.1, max(0, until - time.monotonic())))
    except OSError as e:
        print(f"diagnostic supervisor I/O error: {e}", file=sys.stderr)
        result, reason, drain = 125, "supervisor-io-error", False
    finally:
        rc = child.finish(args.term_seconds, args.kill_seconds, drain)
    if quit_mailbox is not None:
        if quit_mailbox.stage == "suspended":
            note("graceful quit: title suspended (not a GPU drain acknowledgement)")
        elif quit_mailbox.stage == "timeout":
            note("graceful quit: title suspend deadline expired")
    windows = child.obs.windows
    seen_3d = int(child.obs.first_3d is not None)
    if rc is None:
        if child.obs.stop is not None:
            note("fatal during unverified cleanup: " + child.obs.stop[1])
        final, report = 125, "cleanup-pending; do not retry"
    else:
        # A process can exit between samples. Recheck once even after a clean exit
        # or signal; the launcher must not clear persistent pending on a restart.
        desktop_failure = desktop.check(note, force=True)
        if result != 70:
            # Do not lose a fatal indicator flushed during bounded cleanup.
            if child.obs.stop is not None:
                result, reason = child.obs.stop
            elif desktop_failure:
                result, reason = 70, desktop_failure
        if result != 70 and not child.output_eof:
            result, reason = 125, "output-not-drained"
        if result is None:
            if rc == 0 and not windows:
                result, reason = 65, "child-exit-without-3d-window"
            elif rc == 0:
                result, reason = 65, "child-exit-before-capture-complete"
            else:
                # The launcher's allowlist must never mistake exit(143) or a
                # signal delivered only to Wine for a cancellation received here.
                result, reason = 125, "child-terminated" if rc < 0 else "child-error-exit"
        final = result
        report = f"finished reason={reason} status={final} child_status={rc} observed_3d_windows={windows} seen_3d={seen_3d}"
    print("WinMac diagnostic: " + report, file=sys.stderr)
    append(log, ("\n[supervisor] " + report + "\n").encode())
    return final


def positive(raw):
    value = float(raw)
    if not math.isfinite(value) or value <= 0:
        raise argparse.ArgumentTypeError("deadline must be positive and finite")
    return value


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--log", required=True, type=Path)
    p.add_argument("--graceful-quit-data", type=Path,
                   help="opt in only for the verified private copied A/B data arm")
    p.add_argument("--startup-seconds", type=positive, default=180)
    p.add_argument("--run-seconds", type=positive, default=120)
    p.add_argument("--stall-seconds", type=positive, default=30)
    p.add_argument("--term-seconds", type=positive, default=2)
    p.add_argument("--kill-seconds", type=positive, default=2)
    p.add_argument("command", nargs=argparse.REMAINDER)
    args = p.parse_args()
    if len(args.command) < 2 or args.command[0] != "--":
        p.error("pass one command after --")
    try:
        with open_log(args.log) as log:
            return supervise(args.command[1:], log, args)
    except OSError as e:
        print(f"WinMac diagnostic: {e}", file=sys.stderr)
        return 125


if __name__ == "__main__":
    sys.exit(main())
