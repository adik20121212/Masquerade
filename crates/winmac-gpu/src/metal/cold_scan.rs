//! Cold-texture sweep: do not materialize full texture keys just to count cold entries.
const UNUSED_HIGH: u64 = 256 << 20;
pub(super) const TOTAL_HIGH: u64 = 3 << 30;

pub(super) fn scan<I, T>(
    entries: I, over: u64, report: bool,
    size: impl Fn(I::Item) -> Option<(bool, u64)>,
    cold_stamp: impl Fn(I::Item) -> Option<u64>,
    record: impl Fn(I::Item, u64) -> T,
) -> (u64, u64, usize, bool, Vec<T>)
where I: Iterator + Clone, I::Item: Copy {
    let (mut live, mut unused, mut cold) = (0, 0, 0);
    let mut candidates = Vec::new();
    for item in entries.clone() {
        match size(item) {
            Some((true, bytes)) => live += bytes,
            Some((false, bytes)) => {
                unused += bytes;
                if (report || over != 0) && let Some(stamp) = cold_stamp(item) {
                    cold += 1;
                    if over != 0 { candidates.push(record(item, stamp)); }
                }
            }
            None => {}
        }
    }
    let fixed = unused > UNUSED_HIGH || live + unused > TOTAL_HIGH;
    if fixed && over == 0 {
        // Only this case needs a second walk. Entries remain in the same read-locked map.
        // Slot counts may change atomically; the write-locked removal rechecks every candidate.
        for item in entries {
            if let Some((false, _)) = size(item) && let Some(stamp) = cold_stamp(item) {
                candidates.push(record(item, stamp));
            }
        }
    }
    (live, unused, cold, fixed, candidates)
}

/// None before the first frame reset. Keep its window afterwards, even
/// after its end: an orphan can become old enough to retire much later.
pub(super) fn reset_window(until: u64, reset_frames: u64) -> Option<(u64, u64)> {
    (until != 0).then(|| (until - reset_frames, until))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    #[test]
    fn target_table_is_not_visited_before_reset_and_old_windows_remain_eligible() {
        let mut walks = Vec::new();
        for (frame, until) in [(15, 0), (300, 0), (315, 420), (720, 420), (735, 855)] {
            if let Some(window) = reset_window(until, 120) {
                walks.push((frame, window));
            }
        }
        // First reset, late retirement from that reset, then a second reset.
        assert_eq!(walks, [(315, (300, 420)), (720, (300, 420)), (735, (735, 855))]);
        assert_eq!(reset_window(120, 120), Some((0, 120)));
    }
    #[test]
    fn below_budget_no_keys_even_when_reported() {
        let resources = vec![16_u64; 11_104];
        for report in [false, true] {
            let checked = Cell::new(0);
            let (_, bytes, count, fixed, candidates) = scan(resources.iter(), 0, report, |&n| Some((false, n)),
                |_| { checked.set(checked.get() + 1); Some(12) }, |_, _| -> u64 { panic!("unneeded record") });
            assert_eq!((bytes, count, fixed), (16 * 11_104, if report { 11_104 } else { 0 }, false));
            assert_eq!(checked.get(), if report { 11_104 } else { 0 });
            assert_eq!(candidates.capacity(), 0);
        }
    }
    #[test]
    fn pressure_and_fixed_threshold_keep_eligible_keys_only() {
        // live, cold, young, excluded target, cold
        for &(over, unused_each, live, fixed) in &[(1, 10, 20, false), (0, 256 << 20, 20, true), (0, 10, 3 << 30, true)] {
            let sizes = [Some((true, live)), Some((false, unused_each)), Some((false, 1)), None, Some((false, 0))];
            for report in [false, true] {
                let (lb, ub, cold, got_fixed, out) = scan(0..sizes.len(), over, report, |i| sizes[i],
                    |i| (i != 2).then_some(i as u64), |i, stamp| (i, stamp));
                assert_eq!((lb, ub, got_fixed), (live, unused_each + 1, fixed));
                if report { assert_eq!(cold, 2); }
                assert_eq!(out, [(1, 1), (4, 4)]);
            }
        }
    }
    #[test]
    fn exact_thresholds_do_not_trigger() {
        let sizes = [Some((true, TOTAL_HIGH - UNUSED_HIGH)), Some((false, UNUSED_HIGH))];
        let (_, _, _, fixed, keys) = scan(sizes.iter(), 0, false, |s| *s, |_| panic!(), |_, _| 0_u64);
        assert!(!fixed);
        assert_eq!(keys.capacity(), 0);
    }
}
