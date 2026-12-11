//! Selects work for a tracked, currently visible texture subresource.
//! The upload plan, bytes and publication are unchanged; page membership is
//! only read for a first upload or a dirty subresource that was all zero.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum Work {
    FirstZero,
    FirstUpload,
    Unchanged,
    Update,
}

#[inline]
pub(super) fn tracked_work(
    tried: bool,
    hash: u64,
    intersects_dirty: impl FnOnce() -> bool,
    all_unmapped: impl FnOnce() -> bool,
) -> Work {
    if !tried || hash == 0 {
        if all_unmapped() {
            Work::FirstZero
        } else {
            Work::FirstUpload
        }
    } else if !intersects_dirty() || (hash == 1 && all_unmapped()) {
        Work::Unchanged
    } else {
        Work::Update
    }
}

/// The smallest prefix that can hold the existing full read spans and meets
/// the layout detiler's minimum for every first-uploaded subresource. An
/// unverified or malformed plan keeps the original full-chain scratch size.
pub(super) fn first_upload_scratch_bytes(
    whole: usize,
    uploads: impl IntoIterator<Item = Option<(usize, usize, usize)>>,
) -> usize {
    uploads.into_iter().try_fold(0, |peak, upload| {
        let (from, end, detile_min) = upload?;
        (from < end && end <= whole && detile_min != 0 && detile_min <= whole)
            .then_some(peak.max(end).max(detile_min))
    }).filter(|&peak| peak != 0).unwrap_or(whole)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn reference(tried: bool, hash: u64, dirt: bool, all_unmapped: bool) -> Work {
        if !tried || hash == 0 {
            return if all_unmapped {
                Work::FirstZero
            } else {
                Work::FirstUpload
            };
        }
        if !dirt || (hash == 1 && all_unmapped) {
            return Work::Unchanged;
        }
        Work::Update
    }

    #[test]
    fn coarse_scratch_covers_both_read_extents_and_detiler_contract() {
        let whole = 4 << 20;
        let coarse = [(0, 128 << 10, 64 << 10), (10, 92 << 10, 512 << 10)];
        assert_eq!(first_upload_scratch_bytes(whole, coarse.map(Some)), 512 << 10);
        assert_eq!(first_upload_scratch_bytes(whole, [Some((0, 1, whole))]), whole);
        assert_eq!(first_upload_scratch_bytes(whole, []), whole);
        for bad in [None, Some((256, 255, 512)), Some((0, whole + 1, 512)),
            Some((0, 64, 0)), Some((0, 64, whole + 1)), Some((8, 8, 64))] {
            assert_eq!(first_upload_scratch_bytes(whole, [Some(coarse[0]), bad]), whole);
        }
    }

    #[test]
    fn every_tracked_plan_decision_matches_the_eager_version() {
        for tried in [false, true] {
            for hash in [0, 1, 2, u64::MAX] {
                for touches in [false, true] {
                    for unmapped in [false, true] {
                        let checks = Cell::new(0);
                        let got = tracked_work(
                            tried,
                            hash,
                            || touches,
                            || {
                                checks.set(checks.get() + 1);
                                unmapped
                            },
                        );
                        assert_eq!(got, reference(tried, hash, touches, unmapped));
                        assert_eq!(
                            checks.get(),
                            u32::from(!tried || hash == 0 || (touches && hash == 1))
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn visible_array_texture_avoids_redundant_page_tests_without_changing_ops() {
        const MIPS: usize = 8;
        const SLICES: usize = 48;
        let checks = Cell::new(0);
        let mut old = Vec::new();
        let mut new = Vec::new();
        // A finer descriptor now views level 2. Some finer subresources have
        // not uploaded; neighbors are populated, unmapped, or newly dirty.
        for slice in 0..SLICES {
            for mip in 2..MIPS {
                let (hash, touches, unmapped) = match (slice, mip) {
                    (4, 2) => (0, false, false),
                    (5, 2) => (0, false, true),
                    (7, 4) => (1, true, true),
                    (8, 4) => (1, true, false),
                    (9, 6) => (9, true, false),
                    (_, 5) => (1, false, true),
                    _ => (9, false, false),
                };
                old.push(reference(true, hash, touches, unmapped));
                new.push(tracked_work(
                    true,
                    hash,
                    || touches,
                    || {
                        checks.set(checks.get() + 1);
                        unmapped
                    },
                ));
            }
        }
        assert_eq!(new, old);
        assert_eq!(new.len(), 288);
        assert_eq!(checks.get(), 4);
    }
}
