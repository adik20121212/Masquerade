//! CPU-only planning for optional, bounded deferral of known-small wraps.
use std::collections::VecDeque;

pub(super) const MAX_WRAP_BYTES: usize = 256 << 10;
const MIN_IMMEDIATE: usize = 64;
const MAX_DEFERRED: usize = 32; // At most 8 MiB of known wrapped ranges.
const MAX_QUEUE: usize = 256;
const MIN_HEADROOM: u64 = 256 << 20;
const MAX_COMPLETION_LAG: u64 = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Kind {
    /// Independently wrapped, bounded mapping; eligible to defer once.
    SmallWrap,
    /// Unknown object, or a wrap that has already had its one deferral.
    Object,
    /// Raw host allocation; may be paired with a Metal object.
    Memory,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Split {
    pub(super) release_now: usize,
    pub(super) defer: usize,
}

/// Valid memory figures from a single successful bridge poll. Construction
/// accepts no cached fallback; the frame also has to match the caller.
#[derive(Clone, Copy, Debug)]
pub(crate) struct MemoryPoll {
    frame: u64,
    used: u64,
    target: u64,
}

pub(crate) fn verified_memory_poll(
    frame: u64,
    transport_status: i32,
    working_set: u64,
    used: u64,
    target: u64,
) -> Option<MemoryPoll> {
    (transport_status == 0 && working_set != 0 && used != 0 && target != 0).then_some(MemoryPoll {
        frame,
        used,
        target,
    })
}

pub(super) fn has_headroom(
    frame: u64,
    finished: u64,
    memory: Option<MemoryPoll>,
    pressure_or_error: bool,
) -> bool {
    !pressure_or_error
        && frame
            .checked_sub(finished)
            .is_some_and(|lag| lag <= MAX_COMPLETION_LAG)
        && memory.is_some_and(|poll| {
            poll.frame == frame && poll.target.saturating_sub(poll.used) >= MIN_HEADROOM
        })
}

pub(super) fn split<T>(
    queue: &VecDeque<(u64, T)>,
    finished: u64,
    age: u64,
    allowed: bool,
    kind: impl Fn(&T) -> Kind,
) -> Option<Split> {
    // Fast fall-through; the caller then uses the stock path without a census.
    if !allowed || queue.len() <= MIN_IMMEDIATE || queue.len() > MAX_QUEUE {
        return None;
    }
    let mut eligible: usize = 0;
    for (at, item) in queue {
        if !at.checked_add(age).is_some_and(|due| due <= finished) {
            break;
        }
        if kind(item) == Kind::Memory {
            // Preserve the stock Metal-release-before-VirtualFree batch.
            return None;
        }
        eligible += 1;
    }
    let mut defer = 0;
    for index in (eligible.saturating_sub(MAX_DEFERRED).max(MIN_IMMEDIATE)..eligible).rev() {
        // Only an eligible suffix may stay queued. Don't skip objects in it.
        if kind(&queue[index].1) != Kind::SmallWrap {
            break;
        }
        defer += 1;
    }
    (defer != 0).then_some(Split {
        release_now: eligible - defer,
        defer,
    })
}

#[cfg(test)]
mod tests {
    use super::Kind::*;
    use super::*;

    fn at(frame: u64, count: usize, kind: Kind) -> VecDeque<(u64, Kind)> {
        (0..count).map(|_| (frame, kind)).collect()
    }

    fn planned(queue: &VecDeque<(u64, Kind)>, completed: u64) -> Option<Split> {
        split(queue, completed, 4, true, |k| *k)
    }

    #[test]
    fn only_old_enough_prefix_can_be_touched_and_fifo_suffix_is_bounded() {
        let mut queue = at(10, 128, SmallWrap);
        queue.extend(at(11, 8, SmallWrap));
        assert_eq!(planned(&queue, 13), None);
        assert_eq!(
            planned(&queue, 14),
            Some(Split {
                release_now: 96,
                defer: 32
            })
        );
        // Even an older-looking entry after a still-live front cannot pass it.
        let mut blocked = at(11, 1, SmallWrap);
        blocked.extend(at(10, 128, SmallWrap));
        assert_eq!(planned(&blocked, 14), None);
    }

    #[test]
    fn stock_objects_and_virtual_free_preserve_their_original_order() {
        let mut queue = at(10, 80, SmallWrap);
        queue[75].1 = Object;
        assert_eq!(
            planned(&queue, 14),
            Some(Split {
                release_now: 76,
                defer: 4
            })
        );
        queue[3].1 = Memory;
        assert_eq!(planned(&queue, 14), None);
        queue[3].1 = SmallWrap;
        queue[79].1 = Object;
        assert_eq!(planned(&queue, 14), None);
    }

    #[test]
    fn bypasses_scan_on_pressure_and_large_backlog() {
        for (allowed, len) in [(false, 100), (true, MAX_QUEUE + 1)] {
            assert_eq!(
                split(&at(10, len, SmallWrap), 14, 4, allowed, |_| panic!(
                    "unneeded scan"
                )),
                None
            );
        }
        assert_eq!(MAX_WRAP_BYTES * MAX_DEFERRED, 8 << 20);
    }

    #[test]
    fn already_deferred_objects_leave_first_and_cannot_be_deferred_again() {
        let mut queue = at(10, 65, SmallWrap);
        assert_eq!(
            planned(&queue, 14),
            Some(Split {
                release_now: 64,
                defer: 1
            })
        );
        for _ in 0..64 {
            queue.pop_front();
        }
        queue[0].1 = Object;
        queue.extend(at(11, 128, SmallWrap));
        assert_eq!(planned(&queue, 14), None);
        assert_eq!(
            planned(&queue, 15),
            Some(Split {
                release_now: 97,
                defer: 32
            })
        );
        assert_eq!(queue[0].1, Object);
    }

    #[test]
    fn requires_positive_headroom_and_recent_completion() {
        let ok = verified_memory_poll(20, 0, 24 << 30, 1 << 30, (1 << 30) + MIN_HEADROOM);
        let too_close =
            verified_memory_poll(20, 0, 24 << 30, 1 << 30, (1 << 30) + MIN_HEADROOM - 1);
        let over = verified_memory_poll(20, 0, 24 << 30, 2 << 30, 1 << 30);
        assert!(has_headroom(20, 18, ok, false));
        assert!(!has_headroom(20, 17, ok, false));
        assert!(!has_headroom(20, 21, ok, false));
        assert!(!has_headroom(20, 20, ok, true));
        assert!(!has_headroom(20, 20, None, false));
        assert!(!has_headroom(20, 20, too_close, false));
        assert!(!has_headroom(20, 20, over, false));
    }

    #[test]
    fn a_failed_current_poll_never_uses_the_earlier_healthy_numbers() {
        let earlier = verified_memory_poll(19, 0, 24 << 30, 1 << 30, 10 << 30);
        assert!(has_headroom(19, 19, earlier, false));
        assert!(!has_headroom(20, 20, earlier, false));
        for (transport, working_set, used, target) in [
            (0, 0, 1 << 30, 10 << 30),
            (0, 24 << 30, 0, 10 << 30),
            (0, 24 << 30, 1 << 30, 0),
            (-1, 24 << 30, 1 << 30, 10 << 30),
        ] {
            let current = verified_memory_poll(20, transport, working_set, used, target);
            assert!(current.is_none());
            assert!(!has_headroom(20, 20, current, false));
        }
        let current = verified_memory_poll(20, 0, 24 << 30, 1 << 30, 10 << 30);
        assert!(has_headroom(20, 20, current, false));
    }
}
