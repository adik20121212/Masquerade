use super::SubmitArgs;
use super::proposed::{Disposition, Evidence, Execution, ExecutionAck};
use std::ffi::c_void;
use std::ptr::NonNull;

#[repr(C)]
#[derive(Default)]
struct Observation {
    contiguous: u64,
    ack: u64,
    ack_serial: u64,
    local_releases: u64,
    sites: u64,
}

unsafe extern "C" {
    fn wm_it_begin(predecessor: u64, proved: u64) -> *mut c_void;
    fn wm_it_free(f: *mut c_void);
    fn wm_it_reserve(f: *mut c_void, ticket: u32) -> i32;
    fn wm_it_commit(f: *mut c_void, ticket: u32, site: u32) -> i32;
    fn wm_it_cancel(f: *mut c_void, ticket: u32) -> i32;
    fn wm_it_terminal(f: *mut c_void, ticket: u32, status: u32) -> i32;
    fn wm_it_prove_prior(f: *mut c_void, proved: u64) -> i32;
    fn wm_it_quarantine(f: *mut c_void) -> i32;
    fn wm_it_receipt(f: *mut c_void, accepted: u32, bad: u64, out: *mut SubmitArgs) -> i32;
    fn wm_it_poll(f: *mut c_void, out: *mut Observation);
    fn wm_it_peek(f: *mut c_void, out: *mut Observation);
}

struct Fixture(NonNull<c_void>);

impl Drop for Fixture {
    fn drop(&mut self) {
        // SAFETY: unique owned FFI fixture; callbacks are transcript operations.
        unsafe { wm_it_free(self.0.as_ptr()) }
    }
}

// assert: contiguous ack action native/rust pin releases effects-per-kind poisoned sites-bitmask
const TRANSCRIPT: &str = "
case complete_all 10 8
reserve 0
commit 0 pre
reserve 1
commit 1 temporal
reserve 2
commit 2 pre
reserve 3
commit 3 spatial
reserve 4
commit 4 tail
receipt accept 11 0
assert 8 pending wait 0 0 no 15
terminal 4 ok
terminal 3 ok
assert 8 pending wait 0 0 no 15
terminal 1 ok
terminal 2 ok
terminal 0 ok
assert 8 ok wait 0 0 no 15
prior 10
assert 11 ok pay 1 1 no 15
save-ack
assert 11 ok pay 1 1 no 15

case accepted_prefix_error_despite_tail_success 10 8
reserve 0
commit 0 pre
reserve 1
commit 1 spatial
reserve 2
commit 2 tail
receipt accept 11 0
terminal 2 ok
terminal 1 ok
prior 10
assert 10 pending wait 0 0 no 13
terminal 0 error
assert 11 error release 1 0 yes 13
assert 11 error release 1 0 yes 13

case early_failure_while_tail_has_no_callback 10 8
reserve 0
commit 0 pre
reserve 1
commit 1 temporal
reserve 2
commit 2 tail
receipt accept 11 0
terminal 0 error
assert 8 error wait 0 0 yes 11
save-ack
prior 10
terminal 1 unknown
assert 10 error wait 0 0 yes 11
terminal 2 ok
assert 11 error release 1 0 yes 11

case failure_during_encoding_refuses_reserved_tail 10 8
reserve 0
commit 0 pre
reserve 1
terminal 0 error
assert-native-ack 11 error
reject-commit 1 tail
cancel 1
reject-reserve 2
receipt abort 11 64
assert 8 error wait 0 0 yes 1
prior 10
assert 11 error release 1 0 yes 1

case indeterminate_while_tail_has_no_callback 12 12
reserve 0
commit 0 spatial
reserve 1
commit 1 tail
receipt accept 13 0
terminal 0 unknown
assert 12 unknown wait 0 0 yes 12
save-ack
terminal 1 error
assert 13 unknown release 1 0 yes 12

case independently_numbered_ack_does_not_leak 11 11
reserve 0
commit 0 tail
receipt accept 12 0
terminal 0 ok
assert 12 ok pay 1 1 no 8
assert-foreign 11
assert-foreign 13

case accepted_indeterminate_tail 10 10
reserve 0
commit 0 tail
receipt accept 11 0
terminal 0 unknown
assert 11 unknown release 1 0 yes 8

case abort_after_pre_and_temporal 10 8
reserve 0
commit 0 pre
reserve 1
commit 1 temporal
receipt abort 11 42
assert 8 pending wait 0 0 yes 3
reject-prior 11
terminal 1 ok
assert 8 pending wait 0 0 yes 3
prior 9
terminal 0 error
assert 9 error wait 0 0 yes 3
prior 10
assert 11 error release 1 0 yes 3
assert 11 error release 1 0 yes 3

case abort_with_prior_before_all_callbacks 10 8
reserve 0
commit 0 pre
reserve 1
commit 1 spatial
receipt abort 11 8
prior 10
terminal 1 ok
assert 10 pending wait 0 0 yes 5
terminal 0 ok
assert 11 pending release 1 0 yes 5

case refused_before_any_commit 10 8
reserve 0
cancel 0
receipt abort 0 0
assert 8 pending release 1 0 yes 0

case missing_callback_quarantines_permanently 10 8
reserve 0
commit 0 pre
reserve 1
commit 1 spatial
receipt abort 11 6
prior 10
terminal 1 ok
assert 10 pending wait 0 0 yes 5
quarantine
assert 10 unknown wait 0 0 yes 5
terminal 0 ok
assert 10 unknown wait 0 0 yes 5
";

fn site(s: &str) -> u32 {
    match s {
        "pre" => 0,
        "temporal" => 1,
        "spatial" => 2,
        "tail" => 3,
        _ => panic!("invalid site {s}"),
    }
}

fn status(s: &str) -> u64 {
    match s {
        "pending" => 0,
        "ok" => 1,
        "error" => 2,
        "unknown" => 3,
        _ => panic!("invalid status {s}"),
    }
}

fn read_ack(actual: &Observation, ctx: &str) -> Option<ExecutionAck> {
    let result = match actual.ack {
        0 => return None,
        1 => Execution::AllCommandsSucceeded,
        2 => Execution::Failed,
        3 => Execution::Indeterminate,
        _ => panic!("{ctx}: bad C acknowledgement"),
    };
    Some(ExecutionAck {
        serial: actual.ack_serial,
        result,
    })
}

#[test]
fn actual_c_ledger_and_rust_contract_share_one_receipt_transcript() {
    let mut case = "";
    let mut fixture = None;
    let mut outcome = None;
    let mut serial = 0;
    let mut pin_releases = 0;
    // Downloads, texbacks, CPU writes, and fence signals in this fixture.
    let mut effects = [0u64; 4];
    let mut observed_sites = 0;
    let mut cases = 0;
    let mut acks = Vec::<ExecutionAck>::new();
    for (line, text) in TRANSCRIPT.lines().enumerate() {
        let tokens: Vec<_> = text.split_whitespace().collect();
        let number = |i: usize| tokens[i].parse::<u64>().unwrap();
        if tokens.is_empty() {
            continue;
        }
        if tokens[0] == "case" {
            case = tokens[1];
            // SAFETY: constructor yields a private fake C fixture or null.
            fixture = NonNull::new(unsafe { wm_it_begin(number(2), number(3)) }).map(Fixture);
            assert!(fixture.is_some(), "{case}: C allocation failed");
            outcome = None;
            pin_releases = 0;
            effects = [0; 4];
            cases += 1;
            continue;
        }
        let ctx = format!("{case} transcript line {}: {text}", line + 1);
        let ptr = fixture.as_ref().unwrap().0.as_ptr();
        // SAFETY: the owned fixture is live; no pointer escapes or survives the call.
        unsafe {
            match tokens[0] {
                "reserve" => assert_eq!(wm_it_reserve(ptr, number(1) as u32), 1, "{ctx}"),
                "reject-reserve" => assert_eq!(wm_it_reserve(ptr, number(1) as u32), 0, "{ctx}"),
                "reject-commit" => {
                    assert_eq!(
                        wm_it_commit(ptr, number(1) as u32, site(tokens[2])),
                        0,
                        "{ctx}"
                    )
                }
                "commit" => {
                    assert_eq!(
                        wm_it_commit(ptr, number(1) as u32, site(tokens[2])),
                        1,
                        "{ctx}"
                    )
                }
                "cancel" => assert_eq!(wm_it_cancel(ptr, number(1) as u32), 1, "{ctx}"),
                "terminal" => assert_eq!(
                    wm_it_terminal(ptr, number(1) as u32, status(tokens[2]) as u32),
                    1,
                    "{ctx}"
                ),
                "prior" => assert_eq!(wm_it_prove_prior(ptr, number(1)), 1, "{ctx}"),
                "reject-prior" => assert_eq!(wm_it_prove_prior(ptr, number(1)), 0, "{ctx}"),
                "quarantine" => assert_eq!(wm_it_quarantine(ptr), 1, "{ctx}"),
                "receipt" => {
                    let accept = u32::from(tokens[1] == "accept");
                    let mut args = SubmitArgs::default();
                    assert_eq!(wm_it_receipt(ptr, accept, number(3), &mut args), 1, "{ctx}");
                    assert_eq!(
                        (args.ok, args.serial, args.bad),
                        (u64::from(accept), number(2), number(3)),
                        "{ctx}"
                    );
                    serial = args.serial;
                    outcome = Some(args.proposed_outcome(0));
                }
                "assert-native-ack" => {
                    let mut actual = Observation::default();
                    wm_it_peek(ptr, &mut actual);
                    assert_eq!(
                        (actual.ack_serial, actual.ack),
                        (number(1), status(tokens[2])),
                        "{ctx}"
                    );
                    assert_eq!(actual.local_releases, 0, "{ctx}: pre-receipt pin");
                }
                "save-ack" => {
                    let mut actual = Observation::default();
                    wm_it_peek(ptr, &mut actual);
                    acks.push(read_ack(&actual, &ctx).expect("C reported sticky ack"));
                }
                "assert-foreign" => {
                    let mut actual = Observation::default();
                    wm_it_peek(ptr, &mut actual);
                    assert_eq!(actual.contiguous, serial, "{ctx}: real target is retired");
                    let foreign: Vec<_> = acks
                        .iter()
                        .filter(|ack| ack.serial == number(1))
                        .copied()
                        .collect();
                    assert!(!foreign.is_empty(), "{ctx}");
                    for ack in foreign {
                        let mismatch = Evidence {
                            retired_through: actual.contiguous,
                            ack: Some(ack),
                        };
                        let out = outcome.unwrap();
                        assert_eq!(out.disposition(mismatch), Disposition::Wait, "{ctx}");
                        assert!(!out.cancel_followers(mismatch), "{ctx}");
                    }
                }
                "assert" => {
                    let mut actual = Observation::default();
                    wm_it_poll(ptr, &mut actual);
                    assert_eq!(actual.contiguous, number(1), "{ctx}");
                    assert_eq!(actual.ack, status(tokens[2]), "{ctx}");
                    assert_eq!(
                        actual.ack_serial,
                        if actual.ack == 0 { 0 } else { serial },
                        "{ctx}: C independently reported serial"
                    );
                    let evidence = Evidence {
                        retired_through: actual.contiguous,
                        ack: read_ack(&actual, &ctx),
                    };
                    let out = outcome.unwrap();
                    let disposition = out.disposition(evidence);
                    let expected = match tokens[3] {
                        "wait" => Disposition::Wait,
                        "pay" => Disposition::Pay,
                        "release" => Disposition::ReleaseWithoutEffects,
                        _ => panic!("{ctx}: missing expected disposition"),
                    };
                    assert_eq!(disposition, expected, "{ctx}");
                    if disposition != Disposition::Wait && pin_releases == 0 {
                        pin_releases += 1;
                        if disposition == Disposition::Pay {
                            effects.iter_mut().for_each(|n| *n += 1);
                        }
                    }
                    assert_eq!(actual.local_releases, number(4), "{ctx}: C retention");
                    assert_eq!(pin_releases, number(4), "{ctx}: Rust retention");
                    assert_eq!(effects, [number(5); 4], "{ctx}: guest effects");
                    assert_eq!(out.cancel_followers(evidence), tokens[6] == "yes", "{ctx}");
                    assert_eq!(actual.sites, number(7), "{ctx}: committed site coverage");
                    observed_sites |= actual.sites;
                }
                _ => panic!("{ctx}: unrecognized operation"),
            }
        }
    }
    assert_eq!(cases, 11);
    assert_eq!(observed_sites, 15);
}
