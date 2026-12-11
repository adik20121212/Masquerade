//! The CPU-only contract for reporting an encoded prefix separately from GPU success.

/// Exact arguments of the bridge's existing Submit entry (ABI 28 layout).
#[repr(C)]
#[derive(Default)]
pub(crate) struct SubmitArgs {
    pub(crate) stream: u64,
    pub(crate) words: u64,
    pub(crate) ok: u64,
    pub(crate) serial: u64,
    pub(crate) bad: u64,
}

// Next-protocol proposal only, not a live change to the ABI-28 runtime.
// Do not use it until the native bridge and queue have a coordinated handshake.
#[cfg(test)]
mod proposed {
    use super::SubmitArgs;

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(super) enum Outcome {
        Committed { serial: u64 },
        Refused { bad: u64 },
        Partial { serial: u64, bad: u64 },
        Unknown,
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(super) enum Disposition {
        Wait,
        Pay,
        ReleaseWithoutEffects,
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(super) enum Execution {
        AllCommandsSucceeded,
        Failed,
        Indeterminate,
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(super) struct ExecutionAck {
        pub(super) serial: u64,
        pub(super) result: Execution,
    }

    #[derive(Clone, Copy, Debug)]
    pub(super) struct Evidence {
        /// Must prove the retirement of every serial through this one. A
        /// maximum callback serial or ABI 28 completion word is not proof.
        pub(super) retired_through: u64,
        /// None while pending. A positive ack covers every command buffer
        /// in the submission, not just the completed tail or shared event.
        pub(super) ack: Option<ExecutionAck>,
    }

    impl Evidence {
        fn execution(self, serial: u64) -> Option<Execution> {
            self.ack
                .filter(|ack| ack.serial == serial)
                .map(|ack| ack.result)
        }
    }

    impl SubmitArgs {
        pub(super) fn proposed_outcome(&self, transport_status: i32) -> Outcome {
            match (transport_status, self.ok, self.serial, self.bad) {
                (0, 1, serial, 0) if serial != 0 => Outcome::Committed { serial },
                (0, 0, 0, bad) => Outcome::Refused { bad },
                (0, 0, serial, bad) => Outcome::Partial { serial, bad },
                _ => Outcome::Unknown,
            }
        }
    }

    impl Outcome {
        /// A refused batch may already have authorized work through PENDING,
        /// even if native rejected it before its first commit.
        pub(super) fn cancel_followers(self, evidence: Evidence) -> bool {
            match self {
                Self::Committed { serial } => {
                    matches!(
                        evidence.execution(serial),
                        Some(Execution::Failed | Execution::Indeterminate)
                    )
                }
                _ => true,
            }
        }

        pub(super) fn disposition(self, evidence: Evidence) -> Disposition {
            match self {
                Self::Committed { serial } if serial <= evidence.retired_through => {
                    match evidence.execution(serial) {
                        Some(Execution::AllCommandsSucceeded) => Disposition::Pay,
                        Some(Execution::Failed | Execution::Indeterminate) => {
                            Disposition::ReleaseWithoutEffects
                        }
                        None => Disposition::Wait,
                    }
                }
                Self::Refused { .. } => Disposition::ReleaseWithoutEffects,
                Self::Partial { serial, .. } if serial <= evidence.retired_through => {
                    Disposition::ReleaseWithoutEffects
                }
                _ => Disposition::Wait,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::proposed::*;
    use super::*;
    use std::cell::Cell;
    use std::mem::{align_of, offset_of, size_of};

    fn retired_through(retired_through: u64) -> Evidence {
        Evidence {
            retired_through,
            ack: None,
        }
    }

    fn confirmed(retired_through: u64, serial: u64, result: Execution) -> Evidence {
        Evidence {
            retired_through,
            ack: Some(ExecutionAck { serial, result }),
        }
    }

    #[test]
    fn abi_layout_is_five_u64_words_in_c_order() {
        assert_eq!(size_of::<SubmitArgs>(), 40);
        assert_eq!(align_of::<SubmitArgs>(), 8);
        assert_eq!(
            [
                offset_of!(SubmitArgs, stream),
                offset_of!(SubmitArgs, words),
                offset_of!(SubmitArgs, ok),
                offset_of!(SubmitArgs, serial),
                offset_of!(SubmitArgs, bad)
            ],
            [0, 8, 16, 24, 32]
        );
    }

    #[test]
    fn normal_commit_keeps_resources_and_effects_until_its_own_serial() {
        let args = SubmitArgs {
            ok: 1,
            serial: 11,
            ..Default::default()
        };
        let outcome = args.proposed_outcome(0);
        assert_eq!(outcome, Outcome::Committed { serial: 11 });
        assert_eq!(
            outcome.disposition(confirmed(10, 11, Execution::AllCommandsSucceeded)),
            Disposition::Wait
        );
        let proof = confirmed(11, 11, Execution::AllCommandsSucceeded);
        assert_eq!(outcome.disposition(proof), Disposition::Pay);
        assert!(!outcome.cancel_followers(proof));
    }

    #[test]
    fn retirement_without_execution_acknowledgment_is_not_success() {
        let args = SubmitArgs {
            ok: 1,
            serial: 11,
            ..Default::default()
        };
        let outcome = args.proposed_outcome(0);
        // The completion word can advance for an Error status in ABI 28.
        // Even a separately proven contiguous retirement does not prove execution.
        assert_eq!(outcome.disposition(retired_through(11)), Disposition::Wait);
        assert_eq!(
            outcome.disposition(confirmed(12, 12, Execution::AllCommandsSucceeded)),
            Disposition::Wait
        );
    }

    #[test]
    fn error_or_terminal_unknown_never_pays_and_cancels_followers_before_retirement() {
        let args = SubmitArgs {
            ok: 1,
            serial: 11,
            ..Default::default()
        };
        let outcome = args.proposed_outcome(0);
        for result in [Execution::Failed, Execution::Indeterminate] {
            let pending = confirmed(10, 11, result);
            assert!(outcome.cancel_followers(pending));
            assert_eq!(outcome.disposition(pending), Disposition::Wait);
            assert_eq!(
                outcome.disposition(confirmed(11, 11, result)),
                Disposition::ReleaseWithoutEffects
            );
        }
    }

    #[test]
    fn true_rejection_at_word_zero_owns_no_new_gpu_work_but_invalidates_followers() {
        let args = SubmitArgs::default();
        let outcome = args.proposed_outcome(0);
        assert_eq!(outcome, Outcome::Refused { bad: 0 });
        assert_eq!(
            outcome.disposition(retired_through(0)),
            Disposition::ReleaseWithoutEffects
        );
        assert!(
            outcome.cancel_followers(retired_through(0)),
            "predicted writes already admitted followers"
        );
    }

    #[test]
    fn partial_error_uses_retirement_serial_not_the_previous_successful_serial() {
        let args = SubmitArgs {
            ok: 0,
            serial: 11,
            bad: 42,
            ..Default::default()
        };
        let outcome = args.proposed_outcome(0);
        assert_eq!(
            outcome,
            Outcome::Partial {
                serial: 11,
                bad: 42
            }
        );
        assert!(outcome.cancel_followers(retired_through(10)));
        assert_eq!(outcome.disposition(retired_through(10)), Disposition::Wait);
        assert_eq!(
            outcome.disposition(confirmed(11, 11, Execution::AllCommandsSucceeded)),
            Disposition::ReleaseWithoutEffects
        );
    }

    #[test]
    fn bridge_status_and_malformed_success_cannot_release_unknown_gpu_work() {
        for (status, args) in [
            (1, SubmitArgs::default()),
            (
                0,
                SubmitArgs {
                    ok: 1,
                    ..Default::default()
                },
            ),
            (
                0,
                SubmitArgs {
                    ok: 2,
                    serial: 11,
                    ..Default::default()
                },
            ),
            (
                0,
                SubmitArgs {
                    ok: 1,
                    serial: 11,
                    bad: 42,
                    ..Default::default()
                },
            ),
        ] {
            let outcome = args.proposed_outcome(status);
            assert_eq!(outcome, Outcome::Unknown);
            assert!(outcome.cancel_followers(retired_through(0)));
            assert_eq!(
                outcome.disposition(retired_through(u64::MAX)),
                Disposition::Wait
            );
        }
    }

    #[test]
    fn failed_dispatch_launch_never_calls_success_settlement() {
        let paid = Cell::new(0);
        let released = Cell::new(0);
        let refused = SubmitArgs {
            ok: 0,
            serial: 0,
            bad: 40,
            ..Default::default()
        };
        let partial = SubmitArgs {
            ok: 0,
            serial: 11,
            bad: 42,
            ..Default::default()
        };
        let success = SubmitArgs {
            ok: 1,
            serial: 12,
            ..Default::default()
        };
        let settle =
            |args: &SubmitArgs, evidence| match args.proposed_outcome(0).disposition(evidence) {
                Disposition::Pay => paid.set(paid.get() + 1),
                Disposition::ReleaseWithoutEffects => released.set(released.get() + 1),
                Disposition::Wait => {}
            };
        settle(&refused, retired_through(10));
        settle(&partial, retired_through(10));
        assert_eq!((paid.get(), released.get()), (0, 1));
        settle(&partial, retired_through(11));
        assert_eq!((paid.get(), released.get()), (0, 2));
        settle(&success, retired_through(11));
        settle(&success, retired_through(12));
        assert_eq!((paid.get(), released.get()), (0, 2));
        settle(&success, confirmed(12, 12, Execution::AllCommandsSucceeded));
        assert_eq!((paid.get(), released.get()), (1, 2));
    }
}
