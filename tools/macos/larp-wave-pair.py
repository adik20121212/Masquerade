#!/usr/bin/env python3
"""CPU-only LARP RC4 experiment. Validate by default; optional four-file overlay.
Never replaces files in Downloads, the checkout, or the installed launcher.
Preparation is not activation. In a later A/B, use this only as an overlay
on the original LARP pack with a verified Wave32 pipeline and stock fallback.
"""
import argparse
import hashlib
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import tempfile

# This is not a general DXIL rewrite. Accept only these exact original bytes,
# fixed producer/consumer SSA structure, and the reviewed workgroup geometry.
RECIPES = (
    (("0f9382de73901605", "f76abe011ea678b3"),
     "245f06cd3e9cd173c0118633514b51d198e73c18743254b828a7e2fd71ef078d",
     (3378, 3382, 3407, 3409, 3392, 3415, 3411, 3413, 3416, 3417)),
    (("ca91c1392fd098a4", "d5f6125b52723fc9"),
     "bba8c1a2b9e0ef678ec204f74a7713d6025a9c3737add3c1c0451188f60bfd72",
     (3958, 3962, 3987, 3989, 3972, 3995, 3991, 3993, 3996, 3997)),
)
# Same four lengths and full hashes as pipeline/larp_wave_pair.rs. Refuse
# converter/DXC drift before publishing a folder the runtime would ignore.
OVERLAY_PINS = {
    f"{name}.compute.dxil": (size, digest)
    for recipe, (size, digest) in zip(RECIPES, (
        (32700, "db07a88c8b8cd1839c21c6bba4f522834b5ced80615f2c5bd6bc556ff118fb99"),
        (38016, "6458402d374dacaa44817f1410b04747b0f5feb25dc696bb3ed790bbfaa7d1bd"),
    ))
    for name in recipe[0]
}
STOCK_NAME = re.compile(r"[0-9a-f]{16}\.(vertex|pixel|compute|mesh)\.(dxil|views|interface)")
STOCK_COUNTS = {"dxil": 87, "views": 64, "interface": 7}
BARRIER = r"  call void @dx.op.barrier\(i32 80, i32 9\)(?:\s*;.*)?"
NEW_LDS = '@"winmac_probe_pair_tmp"'
INTERFACE = (b"PSV0", b"SFI0", b"RTS0", b"ISG1", b"OSG1", b"PSG1", b"RDAT")

CPU_ASSEMBLER = r'''
#include <dlfcn.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <string>
#include <vector>

typedef int32_t HRESULT;
typedef uint32_t ULONG;
struct GUID {
    uint32_t a;
    uint16_t b, c;
    uint8_t d[8];
};

struct IUnknown {
    virtual HRESULT QueryInterface(const GUID &iid, void **out) = 0;
    virtual ULONG AddRef() = 0;
    virtual ULONG Release() = 0;
};
struct IDxcBlob : IUnknown {
    virtual void *GetBufferPointer() = 0;
    virtual size_t GetBufferSize() = 0;
};
struct IDxcBlobEncoding : IDxcBlob {
    virtual HRESULT GetEncoding(int *known, uint32_t *code_page) = 0;
};
struct IDxcOperationResult : IUnknown {
    virtual HRESULT GetStatus(HRESULT *status) = 0;
    virtual HRESULT GetResult(IDxcBlob **result) = 0;
    virtual HRESULT GetErrorBuffer(IDxcBlob **errors) = 0;
};
// {00000000-0000-0000-C000-000000000046}
static const GUID IID_IUnknown = {0, 0, 0, {0xc0, 0, 0, 0, 0, 0, 0, 0x46}};
// {8BA5FB08-5195-40E2-AC58-0D989C3A0102}
static const GUID IID_IDxcBlob = {0x8ba5fb08, 0x5195, 0x40e2, {0xac, 0x58, 0x0d, 0x98, 0x9c, 0x3a, 0x01, 0x02}};
// {7241D424-2646-4191-97C0-98E96E42FC68}
static const GUID IID_IDxcBlobEncoding = {
    0x7241d424, 0x2646, 0x4191, {0x97, 0xc0, 0x98, 0xe9, 0x6e, 0x42, 0xfc, 0x68}};

static bool same(const GUID &a, const GUID &b) { return !memcmp(&a, &b, sizeof(GUID)); }

// An included file's text, as UTF-8.
struct Text final : IDxcBlobEncoding {
    ULONG refs = 1;
    std::vector<char> bytes;
    HRESULT QueryInterface(const GUID &iid, void **out) override {
        if (!same(iid, IID_IUnknown) && !same(iid, IID_IDxcBlob) && !same(iid, IID_IDxcBlobEncoding)) {
            *out = nullptr;
            return static_cast<HRESULT>(0x80004002); // E_NOINTERFACE
        }
        *out = this;
        refs++;
        return 0;
    }
    ULONG AddRef() override { return ++refs; }
    ULONG Release() override {
        ULONG left = --refs;
        if (!left) delete this;
        return left;
    }
    void *GetBufferPointer() override { return bytes.data(); }
    size_t GetBufferSize() override { return bytes.size(); }
    HRESULT GetEncoding(int *known, uint32_t *code_page) override {
        *known = 1;
        *code_page = 65001;
        return 0;
    }
};

struct IDxcAssembler : IUnknown {
    virtual HRESULT AssembleToContainer(IDxcBlob *, IDxcOperationResult **) = 0;
};
struct IDxcValidator : IUnknown {
    virtual HRESULT Validate(IDxcBlob *, uint32_t, IDxcOperationResult **) = 0;
};
static const GUID clsA = {0xd728db68,0xf903,0x4f80,{0x94,0xcd,0xdc,0xcf,0x76,0xec,0x71,0x51}};
static const GUID iidA = {0x091f7a26,0x1c1f,0x4948,{0x90,0x4b,0xe6,0xe3,0xa8,0xa7,0x71,0xd5}};
static const GUID clsV = {0x8ca3e215,0xf728,0x4cf3,{0x8c,0xdd,0x88,0xaf,0x91,0x75,0x87,0xa1}};
static const GUID iidV = {0xa6e82bd2,0x1fd7,0x4826,{0x98,0x11,0x28,0x57,0xe7,0x97,0xf4,0x9a}};
static bool status(IDxcOperationResult *o, const char *step) {
    HRESULT v = 0;
    if (!o || o->GetStatus(&v) < 0) return false;
    if (v >= 0) return true;
    IDxcBlob *err = nullptr;
    if (o->GetErrorBuffer(&err) >= 0 && err)
        fprintf(stderr, "%s failed: %.*s\n",step,(int)err->GetBufferSize(),(char*)err->GetBufferPointer());
    return false;
}
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    auto lib = dlopen(getenv("DXC_LIB"), RTLD_NOW | RTLD_LOCAL);
    if (!lib) return 3;
    auto create = reinterpret_cast<HRESULT(*)(const GUID&, const GUID&,void**)>(dlsym(lib,"DxcCreateInstance"));
    IDxcAssembler *assemble = nullptr;
    HRESULT hr = create(clsA,iidA,(void**)&assemble);
    if (hr || !assemble) { fprintf(stderr, "no assembler: %x\n",hr);return 4; }
    FILE *in = fopen(argv[1],"rb");
    if (!in) return 5;
    Text src;
    char buf[65536];
    for (size_t n; (n = fread(buf,1,sizeof buf,in));) src.bytes.insert(src.bytes.end(),buf,buf+n);
    fclose(in);
    IDxcOperationResult *o = nullptr;
    hr = assemble->AssembleToContainer(&src,&o);
    if (hr || !status(o,"assemble")) { fprintf(stderr,"assembly HRESULT=%x\n",hr);return 6; }
    IDxcBlob *obj = nullptr;
    if (o->GetResult(&obj) || !obj) return 7;
    IDxcValidator *v = nullptr;
    hr = create(clsV,iidV,(void**)&v);
    if (hr || !v) { fprintf(stderr,"no validator: %x\n",hr);return 8; }
    IDxcOperationResult *ver = nullptr;
    hr = v->Validate(obj,0,&ver);
    if (hr || !status(ver,"validate")) {fprintf(stderr,"validate HRESULT=%x\n",hr);return 9; }
    FILE *out = fopen(argv[2],"wb");
    if (!out) return 10;
    fwrite(obj->GetBufferPointer(),1,obj->GetBufferSize(),out);
    fclose(out);
    return 0;
}
'''


def require(ok, why):
    if not ok:
        raise ValueError(why)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def parts(data):
    require(data[:4] == b"DXBC", "not a DXIL container")
    word = lambda off: struct.unpack_from("<I", data, off)[0]
    require(word(24) == len(data), "invalid container length")
    result = {}
    for i in range(word(28)):
        at = word(32 + 4 * i)
        end = at + 8 + word(at + 4)
        require(end <= len(data), "invalid container part")
        tag = data[at:at + 4]
        require(tag not in result, "duplicate container part")
        result[tag] = data[at + 8:end]
    return result


def rewrite(text, ids):
    half, dst, cond, yes, no, selected, fr0, fr1, vr0, vr1 = ids
    require(NEW_LDS not in text, "new LDS symbol already exists")
    word = rf"  %{selected} = select i1 %{cond}, i32 %{yes}, i32 %{no}"
    match = re.search("^" + word + "$", text, re.M)
    require(match, "independent value selection not found")
    stores = list(re.finditer(
        rf"^  store i32 %(\d+), i32 addrspace\(3\)\* %{dst}, align 4, !tbaa !\d+$",
        text[:match.start()], re.M))
    require(stores, "flag publication not found")
    start = stores[-1].start()
    after = re.search(rf"^  %{vr1} = load i32, i32 addrspace\(3\)\* %{fr1}, align 4, !tbaa !\d+\n"
                      + BARRIER + "\n", text[match.end():], re.M)
    require(after, "final reader fence not found")
    end = match.end() + after.end()
    old = text[start:end].splitlines()
    require(len(old) == 13 and all(line.startswith("  ") for line in old),
            "exchange must be one straight-line block")
    require(all(re.fullmatch(BARRIER, old[i]) for i in (1, 6, 9, 12)),
            "TGSM rendezvous modes changed")
    require(old[7] == word, "unexpected instruction between exchanges")
    load = lambda target, pointer: rf"  %{target} = load i32, i32 addrspace\(3\)\* %{pointer}, align 4, !tbaa !\d+"
    require(re.fullmatch(load(fr0 + 1, fr0), old[3]) and re.fullmatch(load(fr1 + 1, fr1), old[5])
            and re.fullmatch(load(vr0, fr0), old[10]) and re.fullmatch(load(vr1, fr1), old[11])
            and re.fullmatch(rf"  store i32 %{selected}, i32 addrspace\(3\)\* %{dst}, align 4, !tbaa !\d+", old[8]),
            "producer/consumer layout changed")
    require(re.match(rf"  %{fr0} = getelementptr .*addrspace\(3\)", old[2]) and
            re.match(rf"  %{fr1} = getelementptr .*addrspace\(3\)", old[4]), "flag addresses changed")
    root = re.search(rf"^  %{dst} = getelementptr .*addrspace\(3\).*i32 %(\d+)$", text, re.M)
    require(root and re.search(rf"^  %{root[1]} = or i32 %\d+, %{half}$", text, re.M)
            and re.search(rf"^  %{half} = lshr i32 %\d+, 5$", text, re.M),
            "wave-to-LDS address mismatch")
    require(all(0 <= text.find(f"  %{n} = ") < start for n in (half, cond, yes, no)),
            "fused value reads the shared flag exchange or a later value")
    # Both publications now precede the original leading mode-9 rendezvous.
    # Preserve the final mode-9 barrier before any reuse, and all control
    # edges. Leave a dead use-free add to avoid renumbering old numeric SSA.
    typ = f'[2 x i32], [2 x i32] addrspace(3)* {NEW_LDS}, i32 0'
    new = [
        old[0],
        "  %wm_payload = " + word.split(" = ", 1)[1],
        f"  %wm_wave_ptr = getelementptr inbounds {typ}, i32 %{half}",
        "  store i32 %wm_payload, i32 addrspace(3)* %wm_wave_ptr, align 4",
        *old[1:6],
        f"  %{selected} = add i32 %wm_payload, 0",
        f"  %{vr0} = load i32, i32 addrspace(3)* getelementptr inbounds ({typ}, i32 0), align 4",
        f"  %{vr1} = load i32, i32 addrspace(3)* getelementptr inbounds ({typ}, i32 1), align 4",
        old[12],
    ]
    body = text[:start] + "\n".join(new) + "\n" + text[end:]
    glob = re.search(r"^@.+ = external addrspace\(3\) global \[1027 x i32\], align 4$", body, re.M)
    require(glob, "expected LDS allocation not found")
    return body[:glob.end()] + f"\n{NEW_LDS} = external addrspace(3) global [2 x i32], align 4" + body[glob.end():]


def run(argv, env):
    return subprocess.run([str(x) for x in argv], text=True, stdout=subprocess.PIPE, check=True, env=env).stdout


def variant(repo, work, shader, ids, env, assembler):
    original = work / "input.dxil"
    original.write_bytes(shader)
    dxc = repo / "target/dxc-d3dmetal"
    source = run([dxc, "-dumpbin", original], env)
    candidate = rewrite(source, ids)
    output = []
    for text, count in ((source, 13), (candidate, 11)):
        ll = work / "body.ll"
        ll.write_text(text, encoding="utf-8")
        dxil = work / "body.dxil"
        run([assembler, ll, dxil], env)  # assembly and DXIL validation, no Metal library or pipeline
        report = run([dxc, "-dumpbin", dxil], env)
        require("NumThreads=(64,1,1)" in report and "; WaveSize=32" in report,
                "changed workgroup geometry or missing required DXIL WaveSize(32)")
        require(len(re.findall("^" + BARRIER + "$", report, re.M)) == count, "unexpected emitted barrier count")
        output.append(dxil.read_bytes())
    original_parts, baseline_parts, candidate_parts = map(parts, (shader, *output))
    require(all(original_parts.get(key) == baseline_parts.get(key) == candidate_parts.get(key)
                for key in INTERFACE), "public shader binding interface changed")
    return output[1]


def pinned_digest(path, size=None):
    # Refuse symlinks, FIFOs, directories, and file swaps while checking. O_NONBLOCK
    # is harmless for regular files and keeps a raced-in FIFO from hanging preflight.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as handle:
        before = os.fstat(handle.fileno())
        require(stat.S_ISREG(before.st_mode) and before.st_size > 0,
                f"{path.name}: not a nonempty regular file")
        if size is not None:
            require(before.st_uid == os.getuid() and stat.S_IMODE(before.st_mode) == 0o400,
                    f"{path.name}: expected an owner-only read-only payload")
            require(before.st_size == size, f"{path.name}: wrong payload length")
        digest = hashlib.sha256()
        remaining = before.st_size
        while remaining:
            part = handle.read(min(remaining, 65536))
            require(part, f"{path.name}: shortened during verification")
            digest.update(part)
            remaining -= len(part)
        after = path.lstat()
        require(not handle.read(1) and
                (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns) ==
                (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns),
                f"{path.name}: changed during verification")
        return digest.hexdigest()


def stock_sha256(pack):
    # shader_replace::read() consumes all matching root entries before checking
    # the selected IDs. walks() also queries the complete map. The loader does not
    # recurse into heap-2097152 or nvidia-od, and never reads unrecognized names.
    manifest = hashlib.sha256()
    counts = dict.fromkeys(STOCK_COUNTS, 0)
    for path in sorted(pack.iterdir()):
        matched = STOCK_NAME.fullmatch(path.name)
        if matched:
            counts[matched[2]] += 1
            manifest.update(f"{pinned_digest(path)}  {path.name}\n".encode("ascii"))
    require(counts == STOCK_COUNTS, f"wrong stock loader-visible manifest counts: {counts}")
    return manifest.hexdigest()


def verify_overlay(raw):
    overlay = Path(raw)
    require(overlay.is_absolute() and str(overlay.resolve(strict=True)) == raw and
            all(not part.endswith((" ", ".")) and
                not any(char in '\\:*?"<>|' or ord(char) < 32 for char in part)
                for part in overlay.parts[1:]),
            "overlay must be the canonical absolute Wine-mappable folder")
    info = overlay.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and
            stat.S_IMODE(info.st_mode) == 0o700, "overlay must be an owner-only directory")
    require({p.name for p in overlay.iterdir()} == set(OVERLAY_PINS),
            "overlay must contain exactly the four Wave32 payloads (no missing or extra entries)")
    for filename, (size, digest) in OVERLAY_PINS.items():
        require(pinned_digest(overlay / filename, size) == digest, f"{filename}: wrong overlay SHA-256")


def main():
    repo = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack", type=Path, default=Path.home() / "Downloads/Larp/bin/shader-replace")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--prepare", type=Path, help="opt in: create a new private four-file overlay outside both source trees")
    modes.add_argument("--stock-sha256", action="store_true", help="print the flat stock loader-visible manifest SHA-256")
    modes.add_argument("--verify-overlay", help="read-only exact B overlay preflight (without DXC)")
    args = parser.parse_args()
    if args.verify_overlay is not None:
        verify_overlay(args.verify_overlay)
        return
    pack = args.pack.resolve(strict=True)
    if args.stock_sha256:
        print(stock_sha256(pack))
        return
    env = os.environ.copy()
    env["DXC_LIB"] = env.get("DXC_LIB", str(repo /
        "target/wine-cx/lib/external/D3DMetal.framework/Versions/A/Resources/libdxcompiler.dylib"))
    candidates = {}
    originals = {}
    with tempfile.TemporaryDirectory(prefix="winmac-wave-check-") as tmp:
        work = Path(tmp)
        assembler = work / "assemble-validate"
        helper = work / "assemble.cpp"
        helper.write_text(CPU_ASSEMBLER, encoding="utf-8")
        run(["/usr/bin/clang++", "-arch", "x86_64", "-std=c++17", helper, "-o", assembler], env)
        for names, digest, ids in RECIPES:
            for name in names:
                filename = name + ".compute.dxil"
                source = pack / filename
                require(stat.S_ISREG(source.lstat().st_mode), f"{filename}: source is not a regular file")
                raw = source.read_bytes()
                require(sha(raw) == digest, f"{filename}: source SHA differs; no replacement produced")
                originals[filename] = raw
            new = variant(repo, work, raw, ids, env, assembler)
            for name in names:
                candidates[name + ".compute.dxil"] = new
            print(f'{"/".join(names)}: 13 → 11 TGSM barriers; 64×1×1 and interface unchanged')
    if not args.prepare:
        print("Validation only, nothing installed or copied.")
        return

    require(not args.prepare.is_symlink(), "prepare destination must not be a symlink")
    dest = args.prepare.resolve()
    require(not dest.exists() and dest.parent.is_dir(), "prepare requires a new directory")
    require(not dest.is_relative_to(repo) and not dest.is_relative_to(pack), "destination must be private and outside both source trees")
    with tempfile.TemporaryDirectory(prefix=".winmac-wave-pair-", dir=dest.parent) as temp:
        staged = Path(temp) / "overlay"
        staged.mkdir(mode=0o700)
        for filename, data in candidates.items():
            stock = pack / filename
            require(pinned_digest(stock) == sha(originals[filename]), "input pack changed during preparation")
            out = staged / filename
            out.write_bytes(data)
            out.chmod(0o400)
        verify_overlay(str(staged))
        require(not dest.exists(), "destination appeared during preparation")
        staged.rename(dest)
    print(f"Private candidate folder: {dest}. Not activated; the original was not changed.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, struct.error, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Wave-pair candidate refused: {error}")
