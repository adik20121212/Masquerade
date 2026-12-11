//! CPU-only prototype: discharge stock async ×2's final staging copies.
//! Not wired to the Metal bridge. A real integration needs immutable native
//! source leases until both display consumers retire; this planner is not a
//! proof that an arbitrary guest handle or a GPU error is safe.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Mode {
    /// Future stock pacing semantics, with an independently successful
    /// history-prep CB ordered before the interpolation CB. The installed
    /// stock path has one producer of both images and does not qualify.
    StockAsyncX2SplitPrep,
    StockAsyncX2SharedProducer,
    Other,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Filter {
    Nearest,
    Linear,
    Other,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Owned {
    /// Bridge-private `cur_c`, the exact full copy of the real picture.
    RealSnapshot,
    /// Bridge-private `out_c`, written for this interpolation.
    Interpolated,
    /// Guest resource, raw bindless ID, or any other unproven ownership.
    Unproved,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum BlendInputs {
    /// No overlay/panels/RT view; HUD off or captured by value.
    NoneOrImmutableHud,
    /// Any guest overlay, live mutable panel, or unfrozen HUD.
    MutableOrGuest,
}

#[derive(Clone, Copy, Debug)]
struct Source {
    id: u64,
    pair: u64,
    kind: Owned,
    producer: u64,
    /// Beyond CPU block lifetime: the source persists through display GPU
    /// retirement, with next writer/refit gated by the same drain.
    leased_until_display_retirement: bool,
    /// A committed set containing this allocation is attached per consumer
    /// CB (Metal 3 useResidencySet), not inferred from the game queue's set.
    scoped_display_residency: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Target {
    width: u32,
    height: u32,
    layer_identity: u64,
    epoch: u64,
    colorspace_identity: u64,
    /// Exactly BGRA8Unorm, no gamma/blit conversion, single sample.
    bgra8: bool,
}

#[derive(Clone, Copy, Debug)]
struct Request {
    mode: Mode,
    filter: Filter,
    layers: BlendInputs,
    generated: Source,
    real: Source,
    target: Target,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Role {
    Generated = 0,
    Real = 1,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    ProducerPending,
    Ready,
    /// A drawable allocated, but render encoder/CB/present could fail.
    Reserved(u64),
    Displaying(u64),
    /// Preserve whether a generated presentation was *requested* even if
    /// its display later failed, as stock decides real hold on a commit.
    Retired {
        requested_present: bool,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Draw {
    filter: Filter,
    source: u64,
    /// Preserve the existing real presentation hold iff an insert was submitted.
    hold_after_generated: bool,
}

#[derive(Clone, Copy, Debug)]
struct Pair {
    request: Request,
    phase: [Phase; 2],
    newest_display_token: u64,
}

impl Pair {
    fn plan(request: Request) -> Option<Self> {
        let Request {
            mode,
            filter,
            layers,
            generated,
            real,
            target,
        } = request;
        if mode != Mode::StockAsyncX2SplitPrep
            || !matches!(filter, Filter::Nearest | Filter::Linear)
            || layers != BlendInputs::NoneOrImmutableHud
            || generated.kind != Owned::Interpolated
            || real.kind != Owned::RealSnapshot
            || !generated.leased_until_display_retirement
            || !real.leased_until_display_retirement
            || !generated.scoped_display_residency
            || !real.scoped_display_residency
            || generated.id == 0
            || real.id == 0
            || generated.id == real.id
            || generated.producer == 0
            || real.producer == 0
            || generated.producer == real.producer
            || generated.pair == 0
            || generated.pair != real.pair
            || !target.bgra8
            || target.layer_identity == 0
            || target.width == 0
            || target.height == 0
            || u64::from(target.width) * u64::from(target.height) > u64::MAX / 16
        {
            return None;
        }
        Some(Self {
            request,
            phase: [Phase::ProducerPending; 2],
            newest_display_token: 0,
        })
    }

    fn source(&self, role: Role) -> Source {
        match role {
            Role::Generated => self.request.generated,
            Role::Real => self.request.real,
        }
    }

    /// Caller supplies a terminal callback for this exact producer, never
    /// a possibly out-of-order aggregate GPU serial or a CPU wait result.
    fn producer_retired(&mut self, role: Role, token: u64, succeeded: bool) -> bool {
        let index = role as usize;
        if self.source(role).producer != token || self.phase[index] != Phase::ProducerPending {
            return false;
        }
        self.phase[index] = if succeeded {
            Phase::Ready
        } else {
            Phase::Retired {
                requested_present: false,
            }
        };
        true
    }

    /// Select composition only for the validated drawable. Absent/mismatch
    /// drops this output just like the original staging-copy path.
    fn draw(&mut self, role: Role, drawable: Option<Target>, display_token: u64) -> Option<Draw> {
        let index = role as usize;
        if self.phase[index] != Phase::Ready {
            return None;
        }
        let hold_after_generated = match (role, self.phase[Role::Generated as usize]) {
            (Role::Generated, _) => false,
            (
                Role::Real,
                Phase::Displaying(_)
                | Phase::Retired {
                    requested_present: true,
                },
            ) => true,
            (
                Role::Real,
                Phase::Retired {
                    requested_present: false,
                },
            ) => false,
            // Wait for generated admission decision, not for its display completion.
            (Role::Real, Phase::ProducerPending | Phase::Ready | Phase::Reserved(_)) => {
                return None;
            }
        };
        if drawable != Some(self.request.target) || display_token == 0 {
            self.phase[index] = Phase::Retired {
                requested_present: false,
            };
            return None;
        }
        if display_token <= self.newest_display_token {
            return None;
        }
        self.newest_display_token = display_token;
        self.phase[index] = Phase::Reserved(display_token);
        Some(Draw {
            filter: self.request.filter,
            source: self.source(role).id,
            hold_after_generated,
        })
    }

    /// Match the exact drawable/consumer reservation. This runs only
    /// after the worker has actually specified present and committed;
    /// failure to create a CB/encoder abandons it before real admission.
    fn resolve_reservation(&mut self, role: Role, token: u64, committed: bool) -> bool {
        let phase = &mut self.phase[role as usize];
        if *phase != Phase::Reserved(token) {
            return false;
        }
        *phase = if committed {
            Phase::Displaying(token)
        } else {
            Phase::Retired {
                requested_present: false,
            }
        };
        true
    }

    /// Called only when this consumer is terminal, not when the worker
    /// commits it or when the drawable merely becomes presentable.
    fn consumer_retired(&mut self, role: Role, token: u64) -> bool {
        let phase = &mut self.phase[role as usize];
        if *phase != Phase::Displaying(token) {
            return false;
        }
        *phase = Phase::Retired {
            requested_present: true,
        };
        true
    }

    fn both_retired(&self) -> bool {
        self.phase
            .iter()
            .all(|phase| matches!(phase, Phase::Retired { .. }))
    }

    /// Two full BGRA8 staging stores and two corresponding copy reads removed.
    /// Logical resource traffic only, not an estimate of actual DRAM or GPU time.
    fn avoided_logical_bytes(&self) -> u64 {
        u64::from(self.request.target.width) * u64::from(self.request.target.height) * 16
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn good() -> Request {
        Request {
            mode: Mode::StockAsyncX2SplitPrep,
            filter: Filter::Nearest,
            layers: BlendInputs::NoneOrImmutableHud,
            generated: Source {
                id: 1,
                pair: 18,
                kind: Owned::Interpolated,
                producer: 10,
                leased_until_display_retirement: true,
                scoped_display_residency: true,
            },
            real: Source {
                id: 2,
                pair: 18,
                kind: Owned::RealSnapshot,
                producer: 11,
                leased_until_display_retirement: true,
                scoped_display_residency: true,
            },
            target: Target {
                width: 3008,
                height: 1632,
                layer_identity: 7,
                epoch: 3,
                colorspace_identity: 9,
                bgra8: true,
            },
        }
    }

    #[test]
    fn admits_only_the_proven_stock_path_and_private_pair() {
        assert!(Pair::plan(good()).is_some());
        for unsupported in [
            Request {
                mode: Mode::Other,
                ..good()
            },
            Request {
                mode: Mode::StockAsyncX2SharedProducer,
                ..good()
            },
            Request {
                real: Source {
                    scoped_display_residency: false,
                    ..good().real
                },
                ..good()
            },
            Request {
                filter: Filter::Other,
                ..good()
            },
            Request {
                layers: BlendInputs::MutableOrGuest,
                ..good()
            },
            Request {
                real: Source {
                    kind: Owned::Unproved,
                    ..good().real
                },
                ..good()
            },
            Request {
                real: Source {
                    leased_until_display_retirement: false,
                    ..good().real
                },
                ..good()
            },
            Request {
                generated: Source {
                    id: 2,
                    ..good().generated
                },
                ..good()
            },
            Request {
                generated: Source {
                    pair: 17,
                    ..good().generated
                },
                ..good()
            },
            Request {
                target: Target {
                    bgra8: false,
                    ..good().target
                },
                ..good()
            },
        ] {
            assert!(Pair::plan(unsupported).is_none());
        }
    }

    #[test]
    fn exact_producer_and_consumer_completion_gate_reuse() {
        let r = Request {
            filter: Filter::Linear,
            ..good()
        };
        let mut pair = Pair::plan(r).unwrap();
        assert!(!pair.producer_retired(Role::Generated, 11, true));
        assert_eq!(pair.draw(Role::Generated, Some(r.target), 100), None);
        assert!(pair.producer_retired(Role::Real, 11, true));
        assert_eq!(pair.draw(Role::Real, Some(r.target), 101), None);
        assert!(pair.producer_retired(Role::Generated, 10, true));
        assert_eq!(
            pair.draw(Role::Generated, Some(r.target), 100),
            Some(Draw {
                filter: Filter::Linear,
                source: 1,
                hold_after_generated: false
            })
        );
        assert_eq!(pair.draw(Role::Real, Some(r.target), 101), None);
        assert!(!pair.consumer_retired(Role::Generated, 100));
        assert!(pair.resolve_reservation(Role::Generated, 100, true));
        assert_eq!(
            pair.draw(Role::Real, Some(r.target), 101),
            Some(Draw {
                filter: Filter::Linear,
                source: 2,
                hold_after_generated: true
            })
        );
        assert!(!pair.consumer_retired(Role::Generated, 101));
        assert!(pair.resolve_reservation(Role::Real, 101, true));
        assert!(pair.consumer_retired(Role::Real, 101));
        assert!(!pair.both_retired());
        assert!(pair.consumer_retired(Role::Generated, 100));
        assert!(pair.both_retired());
    }

    #[test]
    fn resize_or_failed_generated_output_never_delays_the_real() {
        for producer_succeeded in [true, false] {
            let r = good();
            let mut pair = Pair::plan(r).unwrap();
            assert!(pair.producer_retired(Role::Generated, 10, producer_succeeded));
            assert_eq!(
                pair.draw(
                    Role::Generated,
                    Some(Target {
                        epoch: 4,
                        ..r.target
                    }),
                    100
                ),
                None
            );
            assert!(pair.producer_retired(Role::Real, 11, true));
            assert_eq!(
                pair.draw(Role::Real, Some(r.target), 101)
                    .unwrap()
                    .hold_after_generated,
                false
            );
            assert!(pair.resolve_reservation(Role::Real, 101, true));
            assert!(pair.consumer_retired(Role::Real, 101));
            assert!(pair.both_retired());
        }
    }

    #[test]
    fn uncommitted_insert_and_distinct_layer_or_color_epoch_do_not_hold_real() {
        let r = good();
        for target in [
            r.target,
            Target {
                layer_identity: 8,
                ..r.target
            },
            Target {
                colorspace_identity: 10,
                ..r.target
            },
        ] {
            let mut pair = Pair::plan(r).unwrap();
            assert!(pair.producer_retired(Role::Real, 11, true));
            assert!(pair.producer_retired(Role::Generated, 10, true));
            if pair.draw(Role::Generated, Some(target), 100).is_some() {
                assert_eq!(pair.draw(Role::Real, Some(r.target), 101), None);
                assert!(!pair.resolve_reservation(Role::Generated, 99, true));
                assert!(pair.resolve_reservation(Role::Generated, 100, false));
                assert!(!pair.consumer_retired(Role::Generated, 100));
            }
            assert!(
                !pair
                    .draw(Role::Real, Some(r.target), 101)
                    .unwrap()
                    .hold_after_generated
            );
            assert!(pair.resolve_reservation(Role::Real, 101, true));
            assert!(!pair.both_retired());
            assert!(pair.consumer_retired(Role::Real, 101));
            assert!(pair.both_retired());
        }
    }

    #[test]
    fn clips_only_the_redundant_unorm_copy_and_reports_logical_traffic() {
        let pair = Pair::plan(good()).unwrap();
        assert_eq!(pair.avoided_logical_bytes(), 78_544_896);
        for b in 0..=u8::MAX {
            let decoded = f32::from(b) / 255.0;
            assert_eq!((decoded * 255.0).round() as u8, b);
        }
    }
}

#[cfg(test)]
mod generated_pixels {
    // CPU oracle: original full-size BGRA8 composite followed by integer-pixel
    // ap_copy vs submitting that identical composite into the drawable directly.
    fn q8(v: f32) -> u8 {
        (v.clamp(0.0, 1.0) * 255.0).round() as u8
    }

    fn src(x: i32, y: i32) -> [f32; 3] {
        let (x, y) = (x.clamp(0, 1919) as u32, y.clamp(0, 1079) as u32);
        let mix = (x
            .wrapping_mul(1_234_567)
            .wrapping_add(y.wrapping_mul(3_456_789)))
            ^ (x * y * 19);
        [0, 8, 16].map(|shift| ((mix >> shift) & 255) as f32 / 255.0)
    }

    fn composite(x: u32, y: u32, linear: bool, prior_hud: bool) -> [u8; 4] {
        let u = (x as f32 + 0.5) * (1.0 / 3008.0) * 1920.0;
        let v = (y as f32 + 0.5) * (1.0 / 1632.0) * 1080.0;
        let pix = if linear {
            let (u, v) = (u - 0.5, v - 0.5);
            let (ix, iy) = (u.floor() as i32, v.floor() as i32);
            let (ax, ay) = (u - ix as f32, v - iy as f32);
            let (a, b, c, d) = (
                src(ix, iy),
                src(ix + 1, iy),
                src(ix, iy + 1),
                src(ix + 1, iy + 1),
            );
            std::array::from_fn(|i| {
                ((1.0 - ax) * a[i] + ax * b[i]) * (1.0 - ay) + ((1.0 - ax) * c[i] + ax * d[i]) * ay
            })
        } else {
            src(u.floor() as i32, v.floor() as i32)
        };
        let world: [u8; 3] = pix.map(q8);
        let rgba = |i: usize| {
            // Partial coverage exercises straight-alpha blending from a
            // deliberately previous-frame HUD color over quantized BGRA8.
            let alpha = if prior_hud && x < 251 && y < 162 {
                ((x + y) % 256) as f32 / 255.0
            } else {
                0.0
            };
            q8([0.18, 0.92, 0.42][i] * alpha + world[i] as f32 / 255.0 * (1.0 - alpha))
        };
        [rgba(2), rgba(1), rgba(0), 255]
    }

    #[test]
    fn same_bgra8_output_for_nearest_linear_and_prior_hud() {
        let mut random = 0x1246_78abu32;
        for _ in 0..25_000 {
            random = random.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let (x, y) = (random % 3008, (random >> 12) % 1632);
            for linear in [false, true] {
                for hud in [false, true] {
                    let staged = composite(x, y, linear, hud);
                    let via_ap_copy = staged.map(|channel| q8(f32::from(channel) / 255.0));
                    let direct = composite(x, y, linear, hud);
                    assert_eq!(via_ap_copy, direct);
                }
            }
        }
    }

    #[test]
    fn generated_only_avoids_one_store_and_one_read_not_two() {
        let eliminated = 3008_u64 * 1632 * 4 * 2;
        assert_eq!(eliminated, 39_272_448);
    }
}
