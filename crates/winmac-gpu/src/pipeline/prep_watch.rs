//! Opt-in shader-prep timings. No cache encoding, keys or GPU state are observed or changed.
use std::cell::Cell;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

static ON: AtomicBool = AtomicBool::new(false);

pub(super) fn configure() {
    ON.store(crate::switch::on("WINMAC_SHADER_PREP_TIMING"), Ordering::Relaxed);
}

pub(super) fn enabled() -> bool {
    ON.load(Ordering::Relaxed)
}

#[derive(Default)]
pub(super) struct Prep {
    pub(super) spill: Option<Duration>,
    pub(super) host: HostTime,
    pub(super) unpack: Option<Duration>,
    pub(super) formats: Option<Duration>,
}

impl Prep {
    pub(super) fn log(self, stage: &str, hash: &str, input_bytes: usize, cached: bool, ok: bool) {
        let host = self.host;
        // A known disk hit with exactly one cache read has a single decode envelope.
        // A miss or a corrupt cache/retry can contain retranslation or multiple decodes.
        let (lookup, decode) = host.hit_envelopes(cached);
        let us = |d: Duration| d.as_micros() as u64;
        tracing::info!(
            stage, hash, input_bytes, cached, ok,
            spill = self.spill.is_some(),
            spill_read_us = self.spill.map_or(0, us),
            host_total_us = us(host.total),
            host_cache_reads = host.reads.count,
            host_cache_read_us = us(host.reads.spent),
            hit_split = lookup.is_some(),
            hit_before_read_us = lookup.map_or(0, us),
            hit_after_read_us = decode.map_or(0, us),
            native_unpack_parse_us = self.unpack.map_or(0, us),
            gfx_format_decode_us = self.formats.map_or(0, us),
            "shader prep phases"
        );
    }
}

#[derive(Default)]
pub(super) struct HostTime {
    total: Duration,
    start: Option<Instant>,
    end: Option<Instant>,
    reads: Reads,
}

impl HostTime {
    // Before file read: runtime options, keys, cache lookup and open probe.
    // After file read: HostShader decoding plus tail counters/logging.
    fn hit_envelopes(&self, cached: bool) -> (Option<Duration>, Option<Duration>) {
        if !cached || self.reads.count != 1 {
            return (None, None);
        }
        let before = self.start.zip(self.reads.first).map(|(start, first)| first.saturating_duration_since(start));
        let after = self.end.zip(self.reads.last).map(|(end, last)| end.saturating_duration_since(last));
        (before, after)
    }
}

#[derive(Clone, Copy, Default)]
struct Reads {
    first: Option<Instant>,
    last: Option<Instant>,
    spent: Duration,
    count: u32,
}

impl Reads {
    fn record(&mut self, start: Instant, end: Instant) {
        self.first.get_or_insert(start);
        self.last = Some(end);
        self.spent += end.saturating_duration_since(start);
        self.count += 1;
    }
}

thread_local! {
    static READS: Cell<Option<Reads>> = const { Cell::new(None) };
}

struct Scope(Option<Reads>);

impl Drop for Scope {
    fn drop(&mut self) {
        READS.set(self.0);
    }
}

/// Called around host_shader only; spill reads and translated metadata are outside this scope.
pub(super) fn host<T>(f: impl FnOnce() -> T) -> (T, HostTime) {
    let _scope = Scope(READS.replace(Some(Reads::default())));
    let start = Instant::now();
    let result = f();
    let end = Instant::now();
    let reads = READS.take().unwrap_or_default();
    (result, HostTime { total: end.duration_since(start), start: Some(start), end: Some(end), reads })
}

pub(crate) struct ReadClock(Instant);

impl Drop for ReadClock {
    fn drop(&mut self) {
        let end = Instant::now();
        READS.with(|cell| {
            if let Some(mut reads) = cell.get() {
                reads.record(self.0, end);
                cell.set(Some(reads));
            }
        });
    }
}

/// File reads outside a watched shader-cache lookup do not read a timer.
pub(crate) fn start_file_read() -> Option<ReadClock> {
    (enabled() && READS.with(|cell| cell.get().is_some())).then(|| ReadClock(Instant::now()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn single_hit_separates_lookup_io_and_decode() {
        let at = Instant::now();
        let us = Duration::from_micros;
        let mut reads = Reads::default();
        reads.record(at + us(2), at + us(5));
        let host = HostTime { total: us(12), start: Some(at), end: Some(at + us(12)), reads };
        assert_eq!(host.hit_envelopes(true), (Some(us(2)), Some(us(7))));
        assert_eq!(host.reads.spent, us(3));
        assert_eq!(host.hit_envelopes(false), (None, None));
    }

    #[test]
    fn retries_arent_labeled_single_hit_and_count_all_io() {
        let at = Instant::now();
        let us = Duration::from_micros;
        let mut reads = Reads::default();
        reads.record(at + us(2), at + us(5));
        reads.record(at + us(7), at + us(11));
        let host = HostTime { total: us(12), start: Some(at), end: Some(at + us(12)), reads };
        assert_eq!(host.reads.spent, us(7));
        assert_eq!(host.hit_envelopes(true), (None, None));
    }

    #[test]
    fn file_read_outside_host_scope_is_not_timed() {
        assert!(start_file_read().is_none());
    }
}
