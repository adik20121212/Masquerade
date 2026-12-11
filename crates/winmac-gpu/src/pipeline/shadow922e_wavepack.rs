//! Opt-in, exact no-LARP Series X DXIL overlay for 922e. Never changes the stock
//! HostShader, conversion cache, bindings, or the handle written to command lists.
use std::{fs::File, io::Read, sync::OnceLock};

use super::Shader;

const GAME: &str = "922e1d0ee1e19a8589d51f1b9982bf51d963eccb24bd95670c2f348c32b5635b";
const STOCK: &str = "6613e775722af47aa5260e9c0758c2809d7a75550bb3e27e8866891536759fe7";
const VARIANT: &str = "502f5f7312d7b7039fe0a2df0a22c00e2f02d3cb8862797068e948c7043d5f6c";
const SIZE: usize = 340_680;
// Deliberately sealed shut in this draft. A future version-pinned verifier
// must first bind a distinct B arm to a private no-LARP cohort and emit this
// exact value from env -i only after verifying inputs. Existing launchers and
// setting environment values alone cannot arm this draft.
const SEALED_B_ARM: Option<&str> = Some("winmac-beta-shadow922e-v1-B");

fn has_sealed_b_arm() -> bool {
    SEALED_B_ARM.is_some_and(|seal| {
        std::env::var("WINMAC_BETA_922E_SEALED_ARM").is_ok_and(|value| value == seal)
    })
}

pub(super) fn candidate(shader: &Shader, stock: &[u8]) -> Option<&'static [u8]> {
    static ENABLE: OnceLock<bool> = OnceLock::new();
    static BYTES: OnceLock<Option<Box<[u8]>>> = OnceLock::new();
    // Counted BVH forms always carry overrides, even their group-counted twin.
    if shader.hash != "922e1d0ee1e19a85" || shader.stage != "compute" || shader.options.is_some()
        || !*ENABLE.get_or_init(|| {
            std::env::var("WINMAC_BETA_922E_WAVEPACK").is_ok_and(|v| v == "1")
                && std::env::var("WINMAC_PERF_AB").is_ok_and(|v| v == "1")
                && std::env::var("WINMAC_SHADER_REPLACE").is_ok_and(|v| v == "off")
                && has_sealed_b_arm()
                && std::env::var("WINMAC_CONSOLE").is_ok_and(|v| v == "series-x")
                && crate::console::current() == crate::console::Console::SeriesX
                && crate::metal::on() && !crate::shader_replace::on()
                && crate::shader_cache::runtime_options().shader_clean == 0
                && !std::env::var("WINMAC_BETA_RESOLVE34_CLEAN").is_ok_and(|v| v == "1")
                && !std::env::var("WINMAC_TEMPORAL_PSO_AB").is_ok_and(|v| v == "1")
        })
        || blake3::Hash::from(shader.full_hash).to_hex().as_str() != GAME
        || blake3::hash(stock).to_hex().as_str() != STOCK
    {
        return None;
    }
    BYTES.get_or_init(|| {
        let read = || {
            // The future verifier must pin and own this regular, non-linked
            // path immediately before exec. Refuse non-file/reparse input also
            // here, then verify the actual opened bytes (not just metadata).
            let path = std::path::PathBuf::from(std::env::var_os("WINMAC_BETA_922E_WAVEPACK_DXIL")?);
            if !std::fs::symlink_metadata(&path).ok()?.is_file() {
                return None;
            }
            let file = File::open(&path).ok()?;
            let opened = file.metadata().ok()?;
            if !opened.is_file() || opened.len() != SIZE as u64 {
                return None;
            }
            let mut out = Vec::with_capacity(SIZE + 1);
            file.take((SIZE + 1) as u64).read_to_end(&mut out).ok()?;
            (out.len() == SIZE && blake3::hash(&out).to_hex().as_str() == VARIANT)
                .then(|| out.into_boxed_slice())
        };
        let verified = read();
        if verified.is_none() {
            tracing::warn!("Beta 922e exact DXIL not verified; using stock");
        }
        verified
    }).as_deref()
}
