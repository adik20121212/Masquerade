//! Exactly one no-LARP temporal resolver from the current Series X title build.
//! Keep the stock HostShader alive for its binding contract and PSO fallback.
use std::sync::OnceLock;

use winmac_shader::emit::{HostShader, clean};

use super::Shader;

const ORIGINAL_HASH: &str = "34fb51b8a0312e82127cfd2c2d8ac550b324e493dfacd4fa16514030488175f5";
const STOCK_DXIL: &str = "af3e6607d2832ab0ab31e56af9259bbcbb18d9e39a6c9bc1840348ffca051c1c";
const CLEAN_DXIL: &str = "cc0b594b8913e8576ed052ec88b772409c90f5b3bdc792e5fb5c2dfde20b80ce";
const EXACT: u32 = clean::DEAD | clean::FOLD | clean::REUSE;
static OPTIMISED: OnceLock<Option<Box<[u8]>>> = OnceLock::new();

fn applies(s: &Shader) -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    s.stage == "compute" && s.hash == "34fb51b8a0312e82"
        && s.options.is_none()
        && crate::console::current() == crate::console::Console::SeriesX
        && *ENABLED.get_or_init(|| {
            std::env::var("WINMAC_BETA_RESOLVE34_CLEAN").is_ok_and(|v| v == "1")
                && std::env::var("WINMAC_CONSOLE").is_ok_and(|v| v == "series-x")
                && crate::metal::on()
                && !crate::shader_replace::on()
        })
        && blake3::Hash::from(s.full_hash).to_hex().as_str() == ORIGINAL_HASH
}

/// Compose with existing translation options/fingerprints. Only the named
/// shader may incur one additional translation/cache entry. The ordinary
/// cache version and the stock translation of every shader stay unchanged.
pub(super) fn prepare(s: &Shader, container: &[u8], stock: &HostShader) {
    if !applies(s) {
        return;
    }
    OPTIMISED.get_or_init(|| {
        let verified = || {
            if container.len() != 8600
                || blake3::hash(container).to_hex().as_str() != ORIGINAL_HASH
                || blake3::hash(&stock.dxil).to_hex().as_str() != STOCK_DXIL
            {
                return None;
            }
            let mut options = crate::shader_cache::runtime_options();
            if options.shader_clean != 0 {
                return None;
            }
            options.shader_clean = EXACT;
            let mut candidate = crate::shader_cache::host_shader_with(container, options).0.ok()?;
            let bytes = std::mem::take(&mut candidate.dxil);
            if blake3::hash(&bytes).to_hex().as_str() != CLEAN_DXIL {
                return None;
            }
            let mut contract = stock.clone();
            contract.dxil.clear();
            (candidate == contract).then(|| bytes.into_boxed_slice())
        };
        let result = verified();
        if result.is_none() {
            tracing::warn!(hash = %s.hash, "Beta 34fb exact cleanup not verified; using stock translation");
        }
        result
    });
}

pub(super) fn candidate(s: &Shader) -> Option<&'static [u8]> {
    if !applies(s) {
        return None;
    }
    OPTIMISED.get()?.as_deref()
}
