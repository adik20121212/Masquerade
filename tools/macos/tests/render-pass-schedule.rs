//! CPU-only scheduling prototype for Metal's (K_PASS ... K_END_PASS) stream.
//! No bridge dependency. Compile with rustc --edition=2024 --test and run the binary.
//! The first lane considers only adjacent, proven raster packets. Unknown accesses,
//! command-buffer boundaries and explicit guest commands are never crossed.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Placement {
    heap: u64,
    start: u64,
    end: u64, // exclusive, resolved at this submission rather than cached from recording
    alias_epoch: u64,
}

impl Placement {
    fn valid(self, sealed_epoch: u64) -> bool {
        self.heap != 0 && self.start < self.end && self.alias_epoch == sealed_epoch
    }
    fn overlaps(self, other: Self) -> bool {
        self.heap == other.heap && self.start < other.end && other.start < self.end
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Attachment {
    // The underlying resolved allocation and exact view, not an API handle alone.
    placement: Placement,
    view: u64,
    format: u32,
    level: u16,
    slice: u16,
    plane: u8,
    // Only color attachments are supported initially. Mutable/read-only depth,
    // DSV twins, resolve and MSAA have separate semantics.
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Load {
    Keep,
    Clear,
    DontCare,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Store {
    Store,
    Discard,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Target {
    attachment: Attachment,
    load: Load,
    store: Store,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Use {
    ProvedRead(Placement),
    Write(Placement),
    Unknown,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Raster {
    logical_queue: u32,
    physical_cb: u64,
    alias_epoch: u64,
    extent: [u32; 2],
    samples: u8,
    // Physical color attachment order (including empty slots).
    slots: [Option<Target>; 8],
    accesses: Vec<Use>,
    complete_binding_proof: bool,
    has_depth_stencil: bool,
    resets_all_local_state: bool,
    // Bundles with query, timestamp, indirect work, attachment feedback,
    // resolves, UAV, dynamic indexing with unknown provenance, or mixed
    // compute must not receive this classification.
    draw_only: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct TextureBarrier {
    sync_before: u64,
    sync_after: u64,
    access_before: u64,
    access_after: u64,
    layout_before: u32,
    layout_after: u32,
    subresources: [u32; 6],
    flags: u32,
    placement: Placement,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Event {
    Raster(Raster),
    TextureBarrier(TextureBarrier),
    /// The protected meshlet 4fb41636:cut is never reinterpreted or elided.
    IndirectCut {
        pipeline_hash_prefix: u32,
        wait_for_gpu: bool,
    },
    FlushPreMetalFx,
    Present,
    Unknown,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Step {
    /// Use the first packet's full load/clear descriptors and the last packet's stores.
    Open {
        first: usize,
        last: usize,
    },
    /// Encode original draws and full state in order, even across a fused seam.
    Draw(usize),
    Close,
    /// Forward original event verbatim, preserving all barrier sync/access/layout/range bits.
    Forward(usize),
}

fn eligible(r: &Raster) -> bool {
    if r.physical_cb == 0
        || !r.complete_binding_proof
        || !r.resets_all_local_state
        || !r.draw_only
        || r.has_depth_stencil
        || r.samples != 1
        || r.extent.contains(&0)
        || r.slots.iter().all(Option::is_none)
    {
        return false;
    }
    for (i, slot) in r.slots.iter().enumerate() {
        let Some(slot) = slot else { continue };
        let a = slot.attachment;
        if a.view == 0 || a.format == 0 || !a.placement.valid(r.alias_epoch) {
            return false;
        }
        // Reject aliased attachment slots rather than guessing a subresource layout.
        if r.slots[..i]
            .iter()
            .flatten()
            .any(|b| a.placement.overlaps(b.attachment.placement))
        {
            return false;
        }
        if !r.accesses.iter().all(|u| match *u {
            Use::ProvedRead(p) => p.valid(r.alias_epoch) && !p.overlaps(a.placement),
            Use::Write(_) | Use::Unknown => false,
        }) {
            return false;
        }
    }
    true
}

fn reuse_between(a: &Raster, b: &Raster) -> bool {
    a.logical_queue == b.logical_queue
        && a.physical_cb == b.physical_cb
        && a.alias_epoch == b.alias_epoch
        && a.extent == b.extent
        && eligible(a)
        && eligible(b)
        && a.slots.iter().zip(&b.slots).all(|(x, y)| match (x, y) {
            (None, None) => true,
            (Some(x), Some(y)) => {
                x.attachment == y.attachment && x.store == Store::Store && y.load == Load::Keep
            }
            _ => false,
        })
}

fn schedule(stream: &[Event]) -> Vec<Step> {
    let mut plan = Vec::new();
    let mut i = 0;
    while i < stream.len() {
        // An explicit barrier, present, split, or any unrecognized packet is
        // its own boundary; the caller preserves the exact original command.
        if !matches!(stream[i], Event::Raster(_)) {
            plan.push(Step::Forward(i));
            i += 1;
            continue;
        }
        let mut last = i;
        while last + 1 < stream.len() {
            match (&stream[last], &stream[last + 1]) {
                (Event::Raster(a), Event::Raster(b)) if reuse_between(a, b) => last += 1,
                _ => break,
            }
        }
        if last == i {
            // An unmerged or unproven packet uses the real, original decoder.
            plan.push(Step::Forward(i));
            i += 1;
            continue;
        }
        plan.push(Step::Open { first: i, last });
        for at in i..=last {
            plan.push(Step::Draw(at));
        }
        plan.push(Step::Close);
        i = last + 1;
    }
    plan
}

#[cfg(test)]
mod tests {
    use super::*;

    fn placement(heap: u64, start: u64, end: u64) -> Placement {
        Placement {
            heap,
            start,
            end,
            alias_epoch: 9,
        }
    }

    fn raster(load: Load, store: Store) -> Raster {
        Raster {
            logical_queue: 1,
            physical_cb: 19,
            alias_epoch: 9,
            extent: [1920, 1080],
            samples: 1,
            slots: [
                Some(Target {
                    attachment: Attachment {
                        placement: placement(4, 0, 8 << 20),
                        view: 12,
                        format: 53,
                        level: 0,
                        slice: 1,
                        plane: 0,
                    },
                    load,
                    store,
                }),
                None,
                None,
                None,
                None,
                None,
                None,
                None,
            ],
            accesses: vec![Use::ProvedRead(placement(4, 8 << 20, 12 << 20))],
            complete_binding_proof: true,
            has_depth_stencil: false,
            resets_all_local_state: true,
            draw_only: true,
        }
    }

    #[test]
    fn coalesces_exact_adjacent_attachments_and_uses_first_load_last_store() {
        let mut stream = vec![
            Event::Raster(raster(Load::Clear, Store::Store)),
            Event::Raster(raster(Load::Keep, Store::Store)),
            Event::Raster(raster(Load::Keep, Store::Discard)),
        ];
        assert_eq!(
            schedule(&stream),
            [
                Step::Open { first: 0, last: 2 },
                Step::Draw(0),
                Step::Draw(1),
                Step::Draw(2),
                Step::Close
            ]
        );
        stream.push(Event::Raster(raster(Load::Keep, Store::Store)));
        // The previous original Store::Discard prevents the third-to-fourth seam.
        assert_eq!(
            schedule(&stream),
            [
                Step::Open { first: 0, last: 2 },
                Step::Draw(0),
                Step::Draw(1),
                Step::Draw(2),
                Step::Close,
                Step::Forward(3)
            ]
        );
    }

    #[test]
    fn never_treats_guest_barriers_or_meshlet_cut_as_mergeable_metadata() {
        let exact = TextureBarrier {
            sync_before: 0x0002_0000,
            sync_after: 0x0040_0000,
            access_before: 0x10,
            access_after: 0x80,
            layout_before: 9,
            layout_after: 13,
            subresources: [0, 3, 1, 4, 0, 1],
            flags: 2,
            placement: placement(9, 4096, 8192),
        };
        for boundary in [
            Event::TextureBarrier(exact),
            Event::IndirectCut {
                pipeline_hash_prefix: 0x4fb41636,
                wait_for_gpu: false,
            },
            Event::FlushPreMetalFx,
            Event::Present,
            Event::Unknown,
        ] {
            let input = [
                Event::Raster(raster(Load::Clear, Store::Store)),
                boundary.clone(),
                Event::Raster(raster(Load::Keep, Store::Store)),
            ];
            let out = schedule(&input);
            assert_eq!(out, [Step::Forward(0), Step::Forward(1), Step::Forward(2)]);
            if let Step::Forward(index) = out[1] {
                assert_eq!(input[index], boundary);
            }
        }
    }

    #[test]
    fn rejects_aliases_writes_unknown_uses_and_stale_alias_generations() {
        let a = raster(Load::Clear, Store::Store);
        let mut b = raster(Load::Keep, Store::Store);
        for invalid in [
            Use::ProvedRead(placement(4, 2, 4)),
            Use::Write(placement(9, 0, 4096)),
            Use::Unknown,
            Use::ProvedRead(Placement {
                alias_epoch: 8,
                ..placement(9, 0, 4096)
            }),
            Use::ProvedRead(placement(9, 7, 7)),
        ] {
            b.accesses = vec![invalid];
            assert!(!reuse_between(&a, &b), "{invalid:?}");
        }
    }

    #[test]
    fn rejects_non_load_and_every_nonidentical_attachment_or_context() {
        let a = raster(Load::Clear, Store::Store);
        assert!(!reuse_between(&a, &raster(Load::Clear, Store::Store)));
        assert!(!reuse_between(&a, &raster(Load::DontCare, Store::Store)));
        let b = raster(Load::Keep, Store::Store);
        let changes: [fn(&mut Raster); 14] = [
            |r| r.logical_queue += 1,
            |r| r.physical_cb += 1,
            |r| r.extent[0] -= 1,
            |r| r.samples = 4,
            |r| r.alias_epoch += 1,
            |r| r.slots.swap(0, 1),
            |r| r.slots[0].as_mut().unwrap().attachment.view += 1,
            |r| r.slots[0].as_mut().unwrap().attachment.level += 1,
            |r| r.slots[0].as_mut().unwrap().attachment.slice += 1,
            |r| r.slots[0].as_mut().unwrap().attachment.plane += 1,
            |r| r.has_depth_stencil = true,
            |r| r.resets_all_local_state = false,
            |r| r.complete_binding_proof = false,
            |r| r.draw_only = false,
        ];
        for change in changes {
            let mut changed = b.clone();
            change(&mut changed);
            assert!(!reuse_between(&a, &changed), "{changed:?}");
        }
    }

    #[test]
    fn declines_overlapping_attachment_slots_even_when_views_have_distinct_mips() {
        let mut a = raster(Load::Clear, Store::Store);
        let mut b = raster(Load::Keep, Store::Store);
        for r in [&mut a, &mut b] {
            let mut overlapping = r.slots[0].unwrap();
            overlapping.attachment.view += 1;
            overlapping.attachment.level += 1;
            r.slots[1] = Some(overlapping);
        }
        assert_eq!(
            schedule(&[Event::Raster(a), Event::Raster(b)]),
            [Step::Forward(0), Step::Forward(1)]
        );
    }

    #[test]
    fn preserves_original_raster_and_control_order_in_many_mixed_streams() {
        let mut seed = 0x235d3401u32;
        for _ in 0..128 {
            let mut stream = Vec::new();
            for _ in 0..32 {
                seed ^= seed << 13;
                seed ^= seed >> 17;
                seed ^= seed << 5;
                let event = match seed % 7 {
                    0 => Event::FlushPreMetalFx,
                    1 => Event::IndirectCut {
                        pipeline_hash_prefix: 0x4fb41636,
                        wait_for_gpu: false,
                    },
                    2 => Event::Present,
                    i => {
                        let mut r =
                            raster(if i == 3 { Load::Clear } else { Load::Keep }, Store::Store);
                        r.has_depth_stencil = i == 4;
                        Event::Raster(r)
                    }
                };
                stream.push(event);
            }
            let plan = schedule(&stream);
            let sent = plan
                .iter()
                .filter_map(|s| match s {
                    Step::Draw(index) | Step::Forward(index) => Some(*index),
                    _ => None,
                })
                .collect::<Vec<_>>();
            assert_eq!(sent, (0..stream.len()).collect::<Vec<_>>());
            for op in plan {
                if let Step::Open { first, last } = op {
                    assert!(first < last);
                    for at in first..last {
                        let (Event::Raster(a), Event::Raster(b)) = (&stream[at], &stream[at + 1])
                        else {
                            panic!("crossed a non-raster event");
                        };
                        assert!(!a.has_depth_stencil && !b.has_depth_stencil);
                        assert_eq!(a.slots[0].unwrap().store, Store::Store);
                        assert_eq!(b.slots[0].unwrap().load, Load::Keep);
                    }
                }
            }
        }
    }
}
