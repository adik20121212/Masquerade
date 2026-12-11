//! Optional CPU-only census for REMADE and STALE; never retires resources.

// Fixed worst-case work per list even if a retention bug grows the list.
const MAX_PER_LIST: usize = 4_096;

pub(super) fn enabled(value: Option<&std::ffi::OsStr>) -> bool {
    value.is_some_and(|value| value == "1")
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct Bucket {
    /// Observed entries, not necessarily unique allocations.
    pub(super) entries: usize,
    /// Sum of the observed textures' own size estimates, not device allocation.
    /// Placed textures may share heap memory. Do not add this to Metal's total.
    pub(super) estimated_bytes: u64,
    pub(super) saturated: bool,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct Census {
    /// Exact list length, including entries outside the cap.
    pub(super) list_entries: usize,
    /// When nonzero, all buckets are partial and must not be extrapolated.
    pub(super) omitted_entries: usize,
    pub(super) non_pool: Bucket,
    pub(super) current_pool: Bucket,
    pub(super) old_pool: Bucket,
}

/// Observe REMADE or STALE separately so a caller need not hold both locks.
/// Use one captured current placement for both lists. Inspect the newest
/// retained entries when over the cap, without allocating, cloning,
/// deduplicating, doing residency work or using the data to release anything.
/// The caller supplies (placement, est_bytes) from an existing entry.
pub(super) fn observe<T>(
    list: &[T],
    current: u64,
    mut metadata: impl FnMut(&T) -> (Option<u64>, u64),
) -> Census {
    let omitted_entries = list.len().saturating_sub(MAX_PER_LIST);
    let mut out = Census {
        list_entries: list.len(),
        omitted_entries,
        ..Census::default()
    };
    for entry in &list[omitted_entries..] {
        let (placement, estimated_bytes) = metadata(entry);
        let bucket = match placement {
            None => &mut out.non_pool,
            Some(epoch) if epoch == current => &mut out.current_pool,
            // This matches poolheap::stale's inequality, including any epoch
            // different from the single placement captured by the caller.
            Some(_) => &mut out.old_pool,
        };
        bucket.entries += 1;
        if let Some(sum) = bucket.estimated_bytes.checked_add(estimated_bytes) {
            bucket.estimated_bytes = sum;
        } else {
            bucket.estimated_bytes = u64::MAX;
            bucket.saturated = true;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recording_requires_the_exact_opt_in() {
        use std::ffi::OsStr;

        assert!(!enabled(None));
        for value in ["", "0", "true", "yes", "01"] {
            assert!(!enabled(Some(OsStr::new(value))));
        }
        assert!(enabled(Some(OsStr::new("1"))));
    }

    #[test]
    fn distinct_lists_keep_their_counts_and_estimates_separate() {
        let remade = observe(
            &[(None, 19), (Some(3), 20), (Some(2), 21), (Some(4), 22)],
            3,
            |item| *item,
        );
        let stale = observe(&[(Some(1), 25)], 3, |item| *item);
        assert_eq!((remade.list_entries, remade.omitted_entries), (4, 0));
        assert_eq!(
            remade.non_pool,
            Bucket {
                entries: 1,
                estimated_bytes: 19,
                saturated: false
            }
        );
        assert_eq!(
            remade.current_pool,
            Bucket {
                entries: 1,
                estimated_bytes: 20,
                saturated: false
            }
        );
        // Like poolheap::stale(), all generations other than the captured one differ.
        assert_eq!(
            remade.old_pool,
            Bucket {
                entries: 2,
                estimated_bytes: 43,
                saturated: false
            }
        );
        assert_eq!((stale.list_entries, stale.omitted_entries), (1, 0));
        assert_eq!(stale.old_pool.entries, 1);
        assert_eq!(stale.old_pool.estimated_bytes, 25);
        assert_eq!(stale.non_pool.entries, 0);
    }

    #[test]
    fn cap_has_a_fixed_visit_bound_and_surfaces_incomplete_coverage() {
        let mut rows = vec![(Some(2), 9); MAX_PER_LIST + 3];
        rows[0] = (None, u64::MAX);
        rows[MAX_PER_LIST + 2] = (Some(3), 15);
        let mut calls = 0;
        let report = observe(&rows, 3, |item| {
            calls += 1;
            *item
        });
        assert_eq!(calls, MAX_PER_LIST);
        assert_eq!(report.list_entries, MAX_PER_LIST + 3);
        assert_eq!(report.omitted_entries, 3);
        assert_eq!(report.non_pool.entries, 0);
        assert_eq!(report.current_pool.estimated_bytes, 15);
        assert_eq!(report.old_pool.entries, MAX_PER_LIST - 1);
        assert_eq!(
            report.old_pool.estimated_bytes,
            ((MAX_PER_LIST - 1) * 9) as u64
        );
    }

    #[test]
    fn estimates_do_not_wrap_or_saturate_other_buckets() {
        let report = observe(
            &[
                (None, u64::MAX),
                (Some(3), u64::MAX),
                (Some(3), 1),
                (Some(2), 0),
            ],
            3,
            |item| *item,
        );
        assert_eq!(report.non_pool.estimated_bytes, u64::MAX);
        assert!(!report.non_pool.saturated);
        assert_eq!(report.current_pool.estimated_bytes, u64::MAX);
        assert!(report.current_pool.saturated);
        assert_eq!(
            report.old_pool,
            Bucket {
                entries: 1,
                estimated_bytes: 0,
                saturated: false
            }
        );
    }

    #[test]
    fn observation_does_not_retain_or_drop_input_owners() {
        use std::sync::Arc;

        let list = [Arc::new((Some(2), 50))];
        let owner = Arc::downgrade(&list[0]);
        let report = observe(&list, 2, |item| **item);
        assert_eq!(report.current_pool.entries, 1);
        assert_eq!(owner.strong_count(), 1);
        drop(list);
        assert!(owner.upgrade().is_none());
    }

    #[test]
    fn empty_list_is_exact_without_touching_payloads() {
        assert_eq!(
            observe::<()>(&[], 0, |_| panic!("empty list")),
            Census::default()
        );
    }
}
