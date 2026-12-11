//! Off by default. The input is a separately prepared, local-only overlay;
//! it never participates in stock shader replacement or cache selection.
use std::{
    ffi::c_void,
    io::{ErrorKind, Read},
    path::PathBuf,
    sync::OnceLock,
};
use windows_sys::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use winmac_shader::{Container, DxilProgram, FourCC, ShaderKind};

const FLAG: &str = "WINMAC_LARP_WAVE_PAIR_DIR";
const META: [[u8; 4]; 7] = [
    *b"PSV0", *b"SFI0", *b"RTS0", *b"ISG1", *b"OSG1", *b"PSG1", *b"RDAT",
];

struct Recipe {
    shader: &'static str,
    base_sha: &'static str,
    variant_sha: &'static str,
    size: usize,
    loaded: OnceLock<Option<Vec<u8>>>,
}

const DAY: (&str, &str, usize) = (
    "245f06cd3e9cd173c0118633514b51d198e73c18743254b828a7e2fd71ef078d",
    "db07a88c8b8cd1839c21c6bba4f522834b5ced80615f2c5bd6bc556ff118fb99",
    32700,
);
const FAR: (&str, &str, usize) = (
    "bba8c1a2b9e0ef678ec204f74a7713d6025a9c3737add3c1c0451188f60bfd72",
    "6458402d374dacaa44817f1410b04747b0f5feb25dc696bb3ed790bbfaa7d1bd",
    38016,
);
const fn recipe(shader: &'static str, pair: (&'static str, &'static str, usize)) -> Recipe {
    Recipe {
        shader,
        base_sha: pair.0,
        variant_sha: pair.1,
        size: pair.2,
        loaded: OnceLock::new(),
    }
}
static RECIPES: [Recipe; 4] = [
    recipe("0f9382de73901605", DAY),
    recipe("f76abe011ea678b3", DAY),
    recipe("ca91c1392fd098a4", FAR),
    recipe("d5f6125b52723fc9", FAR),
];

type Algorithm = *mut c_void;
type Open = unsafe extern "system" fn(*mut Algorithm, *const u16, *const u16, u32) -> i32;
type Hash =
    unsafe extern "system" fn(Algorithm, *const u8, u32, *const u8, u32, *mut u8, u32) -> i32;
type Close = unsafe extern "system" fn(Algorithm, u32) -> i32;

struct Crypto {
    open: Open,
    hash: Hash,
    close: Close,
}

impl Crypto {
    fn get() -> Option<&'static Self> {
        static API: OnceLock<Option<Crypto>> = OnceLock::new();
        API.get_or_init(|| {
            // SAFETY: system copy only, with documented CNG signatures.
            // Keep the library reference live for these process-lifetime pointers.
            unsafe {
                let lib = LoadLibraryExW(
                    windows::core::w!("bcrypt.dll").as_ptr(),
                    std::ptr::null_mut(),
                    LOAD_LIBRARY_SEARCH_SYSTEM32,
                );
                if lib.is_null() {
                    return None;
                }
                let symbol = |name: &std::ffi::CStr| GetProcAddress(lib, name.as_ptr().cast());
                Some(Self {
                    open: std::mem::transmute::<_, Open>(symbol(c"BCryptOpenAlgorithmProvider")?),
                    hash: std::mem::transmute::<_, Hash>(symbol(c"BCryptHash")?),
                    close: std::mem::transmute::<_, Close>(symbol(
                        c"BCryptCloseAlgorithmProvider",
                    )?),
                })
            }
        })
        .as_ref()
    }
}

fn sha256_matches(bytes: &[u8], hex: &str) -> Option<bool> {
    let api = Crypto::get()?;
    if hex.len() != 64 {
        return None;
    }
    let size = u32::try_from(bytes.len()).ok()?;
    let mut provider: Algorithm = std::ptr::null_mut();
    let mut got = [0; 32];
    // SAFETY: a live algorithm opened here and closed below; buffers match
    // their given lengths and lived across the synchronous call.
    unsafe {
        if (api.open)(
            &mut provider,
            windows::core::w!("SHA256").as_ptr(),
            std::ptr::null(),
            0,
        ) < 0
            || provider.is_null()
        {
            return None;
        }
        let status = (api.hash)(
            provider,
            std::ptr::null(),
            0,
            bytes.as_ptr(),
            size,
            got.as_mut_ptr(),
            32,
        );
        let _ = (api.close)(provider, 0);
        (status >= 0).then(|| {
            got.iter()
                .enumerate()
                .all(|(i, b)| u8::from_str_radix(&hex[2 * i..2 * i + 2], 16) == Ok(*b))
        })
    }
}

fn same_interface(stock: &[u8], candidate: &[u8]) -> Option<()> {
    let stock = Container::parse(stock).ok()?;
    let candidate = Container::parse(candidate).ok()?;
    let stage = |c: &Container<'_>| {
        DxilProgram::parse(c.part(FourCC::DXIL)?.data)
            .ok()
            .map(|p| (p.kind, p.shader_model))
    };
    let kind = stage(&stock)?;
    if kind.0 != ShaderKind::Compute
        || stage(&candidate) != Some(kind)
        || stock.part(FourCC::PSV0).is_none()
        || stock.part(FourCC(*b"RTS0")).is_some()
        || !META.iter().all(|&id| {
            stock.part(FourCC(id)).map(|p| p.data) == candidate.part(FourCC(id)).map(|p| p.data)
        })
    {
        return None;
    }
    Some(())
}

pub(super) fn overlay(hash: &str, stock: &[u8]) -> Option<&'static [u8]> {
    static DIR: OnceLock<Option<PathBuf>> = OnceLock::new();
    let dir = DIR
        .get_or_init(|| {
            let dir = PathBuf::from(std::env::var_os(FLAG)?);
            dir.is_absolute().then_some(dir)
        })
        .as_ref()?;
    let recipe = RECIPES.iter().find(|r| r.shader == hash)?;
    // Verify the *current* LARP bytes, not just the game's 16-digit lookup ID.
    if sha256_matches(stock, recipe.base_sha) != Some(true) {
        tracing::warn!(
            hash,
            "LARP wave-pair stock hash/API mismatch; stock LARP remains selected"
        );
        return None;
    }
    recipe.loaded.get_or_init(|| {
        let load = || {
            let mut f = std::fs::File::open(dir.join(format!("{hash}.compute.dxil"))).ok()?;
            let mut data = vec![0; recipe.size];
            f.read_exact(&mut data).ok()?;
            if !matches!(f.read_exact(&mut [0]), Err(e) if e.kind() == ErrorKind::UnexpectedEof)
                || sha256_matches(&data, recipe.variant_sha) != Some(true)
            { return None; }
            same_interface(stock, &data)?;
            Some(data)
        };
        let result = load();
        if result.is_none() {
            tracing::warn!(hash, "LARP wave-pair overlay missing, wrong hash or interface; stock LARP remains selected");
        }
        result
    }).as_deref()
}
