"""CPU/file-only integrity tests. The fixture never invokes Wine or a real checkpoint."""
import hashlib
import importlib.util
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


MACOS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("larp_wave_pair", MACOS / "larp-wave-pair.py")
WAVE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(WAVE)

SELECTED = (
    '002e93a6cc2aa355,02737aba304c298a,07c93bfb77fecebb,0873f80dd84a3c5c,'
    '08e50a381bf0a55d,0e64f14fae060d04,0f9382de73901605,0fa0a1fcb90a8d21,'
    '1250dc0656b3c091,17829ac71aab4e8d,221925bf9ed4e06e,22f3f0f74693bff9,'
    '306e8053bb5c7b83,32ed072b9f845048,3592426e3e9142d8,36f04a4ed0ad1d9b,'
    '381ef16494cc782d,3adb6fc86da11a5b,3d121c93c7f9a057,41d9434155880e8a,'
    '43ce3255529b200a,47c46db387f30d7e,4e816e1ef600ddcf,51ada146938b49a2,'
    '534b3645dd344ab2,559d9f0184e15fe3,5f13c9550dc4ab39,645f920002a6a43f,'
    '693d1d787d4a22eb,6d7fe7745ab9c6d8,7ec122fc9eedf367,813783478ebb80e6,'
    '881646f629ed5b13,8e5d070d8d4793ea,96ccb14ef981fd85,9701445db7a7e2f9,'
    '9ac4b1d124bf5473,9ad3577822ed8af2,a1b20bc47e3c9597,a41f0b553a07e79d,'
    'a74a0746279f960d,a96bb7e19625fc8d,aeb93e0888250bd3,afeea48bbb9913ad,'
    'b0f711280e298008,b1e1f8b58b12a8bb,b58eb3ca6ee46427,be1e7049f0bd75d0,'
    'be59cd593738e557,c2d3fdeffa839418,c44697c4f620d86e,ca91c1392fd098a4,'
    'caf96a3229145fa6,d50c03da6d935d87,d5f6125b52723fc9,dbdbf36298727135,'
    'e8c962358d862e3f,e9c39e7efe3c508d,f22a76fcb967ee59,f607780aa8e502d0,'
    'f656e96a62bb116b,f76abe011ea678b3,fb515ca95d694c18,ffd9788ba9fec033'
)


def sha(data):
    return hashlib.sha256(data).hexdigest()


class LaunchChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="wave-launch-fixture-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.home = self.root / "home with spaces"
        self.pack = self.home / "Downloads/Larp/bin/shader-replace"
        self.pack.mkdir(parents=True)
        self.scripts = self.root / "tools/macos"
        self.scripts.mkdir(parents=True)
        for name in ("larp-wave-pair-launch.sh", "larp-wave-pair.py"):
            shutil.copy2(MACOS / name, self.scripts / name)
        # Fixture the old ID selector receipt independently of the new byte manifest.
        # All actual loader-visible paths are created below; no game files are read.
        beta = self.root / "Beta"
        bundle = beta / ".larp-wave-pair-v1"
        bundle.mkdir(parents=True, mode=0o700)
        self.selected = SELECTED
        selector = beta / "larp-tracing-ids.sh"
        selector.write_text(f"printf '%s\\n' '{self.selected}'\n")
        (beta / "prepare-ab-data.sh").write_text("exit 0\n")
        for shader in self.selected.split(","):
            (self.pack / f"{shader}.compute.dxil").write_bytes(b"stock-tracing")
            (self.pack / f"{shader}.compute.views").write_bytes(b"0 0 8 positions\n")
        self.generic = self.pack / "0000000000000023.compute.dxil"
        for index in range(1, 24):
            (self.pack / f"{index:016d}.compute.dxil").write_bytes(b"unselected")
        for index in range(1, 8):
            (self.pack / f"{index:016d}.compute.interface").write_bytes(b"strides 1 2\n")
        self.receipt = bundle / "SHA256"
        self.stage = self.root / "target/metal-beta-larp-wave-pair-v1"
        for dirpath in (self.stage, self.stage / "x86_64-unix", self.stage / "x86_64-windows"):
            dirpath.mkdir(exist_ok=True, parents=True, mode=0o700)
        self.pe = bundle / "winmac.exe"
        self.so = self.stage / "x86_64-unix/winmac_metal.so"
        self.dll = self.stage / "x86_64-windows/winmac_metal.dll"
        for artifact in (self.pe, self.so, self.dll):
            artifact.write_bytes(b"fixture, not a binary")
            artifact.chmod(0o400)
        self.alice = self.home / "Library/Application Support/WinMac Beta Diagnostics/pair-abcdefgh"
        for dirpath in (self.alice, self.alice / "A", self.alice / "B"):
            dirpath.mkdir(exist_ok=True, parents=True, mode=0o700)
        manifest = "".join(f"{sha(p.read_bytes())}  {p.name}\n" for p in sorted(self.pack.iterdir()))
        self.stock = sha(manifest.encode("ascii"))
        self.artifact = sha(b"fixture, not a binary")
        self.checkpoint = sha(b"checkpoint test double")
        self.set_receipt(self.stock)
        self.overlay = self.root / "private overlay"
        self.overlay.mkdir(mode=0o700)

    def set_receipt(self, stock):
        if self.receipt.exists():
            self.receipt.chmod(0o600)
        self.receipt.write_text(
            f"LARP-WAVE-PAIR-V1 {self.artifact} {self.artifact} {self.artifact} "
            f"pair-abcdefgh {self.checkpoint}{' ' + stock if stock else ''}\n"
        )
        self.receipt.chmod(0o400)

    def execute(self, mode, arm, overlay="", env_overrides=None):
        win = lambda p: "Z:" + str(p).replace("/", "\\")
        env = {
            "HOME": str(self.home), "PATH": "/usr/bin:/bin", "WINMAC_SHADER_REPLACE": self.selected,
            "WINMAC_LARP_STOCK_SHA256": self.stock,
            "WINMAC_SHADER_REPLACE_DIR": win(self.pack), "WINMAC_DATA_DIR": win(self.alice / arm),
            "WINMAC_PREBUILT_EXE": str(self.pe), "WINMAC_PREBUILT_SHA256": self.artifact,
            "WINMAC_PREBUILT_BRIDGE_SO_SHA256": self.artifact, "WINMAC_PREBUILT_BRIDGE_DLL_SHA256": self.artifact,
            "BRIDGE_DIR": self.stage.name, "WINMAC_METAL_DLL": win(self.dll), "WINEDLLPATH": str(self.stage),
            "WINMAC_GPU": "metal", "WINMAC_METAL_PROTECT_TARGETS": "1", "WINMAC_CONSOLE": "series-x",
            "WINMAC_OUTPUT": "1920x1080", "WINMAC_FIDELITYFX_NATIVE": "1", "WINMAC_FIDELITYFX_METALFX": "temporal",
            "WINMAC_METAL_RETINA": "1", "WINMAC_METAL_DISPLAY_SYNC": "0", "WINMAC_ASYNC_PRESENT": "1",
            "WINMAC_METALFX_FG": "1", "WINMAC_FG_ADAPTIVE60": "0", "WINMAC_FG_X2_LATE_DROP": "0",
            "WINMAC_METALFX_RGB9E5_FAST": "0", "WINMAC_PERF_AB": "1", "WINMAC_METAL_RT": "only",
            "WINMAC_METAL_RT_POSITIONS_MB": "256", "RAYS": "1",
        }
        args = ["/bin/sh", str(self.scripts / "larp-wave-pair-launch.sh"), mode, arm]
        if mode == "--pins" and overlay:
            args.append(str(overlay))
        if mode == "--verify" and overlay:
            env["WINMAC_LARP_WAVE_PAIR_DIR"] = win(overlay)
        env.update(env_overrides or {})
        return subprocess.run(args, env=env, text=True, capture_output=True)

    def test_b_empty_overlay_refused(self):
        for mode in ("--pins", "--verify"):
            with self.subTest(mode=mode):
                p = self.execute(mode, "B", self.overlay)
                self.assertIn("exactly the four", p.stderr)
                self.assertEqual(p.returncode, 69)

    def make_fixture_payloads(self):
        # Only the source copy in this private fixture uses stand-in payload
        # hashes. Verify the end-to-end gate without needing a shader build.
        helper = self.scripts / "larp-wave-pair.py"
        source = helper.read_text()
        for name, (size, digest) in WAVE.OVERLAY_PINS.items():
            data = bytes([size % 251]) * size
            source = source.replace(digest, sha(data))
            self.write_payload(self.overlay / name, data)
        helper.write_text(source)

    @staticmethod
    def write_payload(path, data):
        if path.exists():
            path.chmod(0o600)
        path.write_bytes(data)
        path.chmod(0o400)

    def test_exact_b_overlay_and_same_receipt_pin(self):
        self.make_fixture_payloads()
        for mode in ("--pins", "--verify"):
            p = self.execute(mode, "B", self.overlay)
            self.assertEqual(p.returncode, 0, p.stderr)
        a = self.execute("--pins", "A")
        b = self.execute("--pins", "B", self.overlay)
        self.assertEqual(a.stdout, b.stdout)
        self.assertEqual(a.stdout.split()[-1], self.stock)
        p = self.execute("--verify", "B", self.overlay, {"WINMAC_LARP_STOCK_SHA256": "0" * 64})
        self.assertEqual(p.returncode, 69)

    def test_b_overlay_rejects_wrong_missing_extra_and_symlink(self):
        self.make_fixture_payloads()
        path = self.overlay / next(iter(WAVE.OVERLAY_PINS))
        original = path.read_bytes()
        for data, error in ((b"z" + original[1:], "wrong overlay SHA-256"),
                            (original[:-1], "wrong payload length")):
            self.write_payload(path, data)
            for mode in ("--pins", "--verify"):
                with self.subTest(mode=mode, check=error):
                    p = self.execute(mode, "B", self.overlay)
                    self.assertIn(error, p.stderr)
                    self.assertEqual(p.returncode, 69)
        path.unlink()
        self.assertEqual(self.execute("--verify", "B", self.overlay).returncode, 69)
        elsewhere = self.root / "even-exact-symlink-content-not-accepted"
        self.write_payload(elsewhere, original)
        path.symlink_to(elsewhere)
        self.assertEqual(self.execute("--verify", "B", self.overlay).returncode, 69)
        path.unlink()
        self.write_payload(path, original)
        (self.overlay / "extra").mkdir()
        self.assertEqual(self.execute("--verify", "B", self.overlay).returncode, 69)

    def test_a_never_allows_an_overlay(self):
        self.make_fixture_payloads()
        for mode in ("--pins", "--verify"):
            p = self.execute(mode, "A", self.overlay)
            self.assertIn("must be absent", p.stderr)
            self.assertEqual(p.returncode, 69)

    def test_stock_member_bytes_and_absence_are_pinned(self):
        self.assertEqual(self.execute("--pins", "A").returncode, 0)
        self.assertEqual(self.execute("--verify", "A").returncode, 0)
        for path in (
            self.generic,
            self.pack / "0000000000000001.compute.interface",
            self.pack / f"{self.selected.split(',')[0]}.compute.views",
        ):
            with self.subTest(path=path):
                original = path.read_bytes()
                path.write_bytes(b"x" + original[1:])  # same name and length
                for mode in ("--pins", "--verify"):
                    p = self.execute(mode, "A")
                    self.assertIn("stock", p.stderr)
                    self.assertEqual(p.returncode, 69)
                path.write_bytes(original)
        (self.pack / "0000000000000001.compute.interface").unlink()
        self.assertEqual(self.execute("--verify", "A").returncode, 69)

    def test_non_inputs_and_nested_variants_do_not_change_stock_manifest(self):
        ignored = self.pack / "heap-2097152"
        ignored.mkdir()
        (ignored / self.generic.name).write_bytes(b"different nested bytes")
        (self.pack / "README.txt").write_bytes(b"not read by the loader")
        p = self.execute("--verify", "A")
        self.assertEqual(p.returncode, 0, p.stderr)

    def test_old_receipt_cannot_authorize_either_arm(self):
        self.set_receipt(None)
        for arm in ("A", "B"):
            p = self.execute("--pins", arm, self.overlay if arm == "B" else "")
            self.assertIn("receipt", p.stderr)
            self.assertEqual(p.returncode, 69)


if __name__ == "__main__":
    unittest.main()
