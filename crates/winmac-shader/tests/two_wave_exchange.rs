//! CPU proof for a local shader rewrite: pair two independent wave32
//! publications in distinct LDS slots, keeping both synchronization edges.
//! No title shader bytecode, GPU calls, or subgroup/lane math modifications.
use std::collections::{HashSet, VecDeque};

#[derive(Clone, Copy)]
enum Step {
    WriteFlag(u8),
    WriteValue(u8),
    Read(u8, u8),
    Fence,
    Commit,
}

/// Scratch dwords 0/1 are reused for every cross-wave exchange.
const SEPARATE: &[Step] = &[
    Step::WriteFlag(0),
    Step::Fence,
    Step::Read(0, 0),
    Step::Read(1, 1),
    Step::Fence,
    Step::WriteValue(0),
    Step::Fence,
    Step::Read(0, 2),
    Step::Read(1, 3),
    Step::Fence,
    Step::Commit,
];
/// Flag scratch is unchanged; value scratch has two fresh dwords.
const PAIRED: &[Step] = &[
    Step::WriteFlag(0),
    Step::WriteValue(2),
    Step::Fence,
    Step::Read(0, 0),
    Step::Read(1, 1),
    Step::Read(2, 2),
    Step::Read(3, 3),
    Step::Fence,
    Step::Commit,
];

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
struct State {
    pcs: [usize; 2],
    lds: [u32; 4],
    read: [[u32; 4]; 2],
}
const ROUNDS: usize = 2;
const VALUES: [[u32; 2]; ROUNDS] = [[0x10, 0x20], [0, u32::MAX]];

#[derive(Debug, PartialEq, Eq)]
struct Result {
    states: usize,
    completions: usize,
    counterexample: Option<State>,
}

/// Model distinct, stable wave slots and deterministic per-wave input
/// selection; that selection is upstream of both exchanges in the real IR
/// and is not part of the proposed rewrite. The bounded state exploration
/// allows either wave to be arbitrarily late within each iteration.
fn explore(code: &[Step], flags: [[u32; 2]; ROUNDS]) -> Result {
    let init = State {
        pcs: [0; 2],
        lds: [0xdead; 4],
        read: [[0xbeef; 4]; 2],
    };
    let end = code.len() * ROUNDS;
    let mut seen = HashSet::from([init]);
    let mut queue = VecDeque::from([init]);
    let mut completions = 0;

    while let Some(state) = queue.pop_front() {
        let push = |next: State, seen: &mut HashSet<State>, queue: &mut VecDeque<State>| {
            if seen.insert(next) {
                queue.push_back(next);
            }
        };
        if state.pcs == [end; 2] {
            completions += 1;
            continue;
        }
        if state.pcs[0] == state.pcs[1] && matches!(code[state.pcs[0] % code.len()], Step::Fence) {
            let next = State {
                pcs: [state.pcs[0] + 1; 2],
                ..state
            };
            push(next, &mut seen, &mut queue);
            continue;
        }

        for wave in 0..2 {
            let pc = state.pcs[wave];
            if pc == end {
                continue;
            }
            let round = pc / code.len();
            let mut next = state;
            next.pcs[wave] += 1;
            match code[pc % code.len()] {
                Step::WriteFlag(base) => next.lds[usize::from(base) + wave] = flags[round][wave],
                Step::WriteValue(base) => next.lds[usize::from(base) + wave] = VALUES[round][wave],
                Step::Read(slot, at) => {
                    next.read[wave][usize::from(at)] = state.lds[usize::from(slot)]
                }
                Step::Fence => continue,
                Step::Commit => {
                    let [flag0, flag1, value0, value1] = state.read[wave];
                    let [exp0, exp1] = flags[round];
                    let [expected0, expected1] = VALUES[round];
                    let chosen = if flag0 != 0 || flag1 == 0 {
                        value0
                    } else {
                        value1
                    };
                    let expected = if exp0 != 0 || exp1 == 0 {
                        expected0
                    } else {
                        expected1
                    };
                    if state.read[wave] != [exp0, exp1, expected0, expected1] || chosen != expected
                    {
                        return Result {
                            states: seen.len(),
                            completions,
                            counterexample: Some(state),
                        };
                    }
                }
            }
            push(next, &mut seen, &mut queue);
        }
    }
    Result {
        states: seen.len(),
        completions,
        counterexample: None,
    }
}

#[test]
fn separately_addressed_wave_exchanges_match_for_all_flags_and_interleavings() {
    for bits in 0..16u32 {
        let flags = [
            [bits & 1, (bits >> 1) & 1],
            [(bits >> 2) & 1, (bits >> 3) & 1],
        ];
        for code in [SEPARATE, PAIRED] {
            let result = explore(code, flags);
            assert_eq!(result.counterexample, None);
            assert!(result.completions > 0);
        }
    }
    let barrier_count = |code: &[Step]| code.iter().filter(|i| matches!(i, Step::Fence)).count();
    assert_eq!((barrier_count(SEPARATE), barrier_count(PAIRED)), (4, 2));
}

#[test]
fn both_retained_barriers_are_necessary() {
    let flags = [[0, 1], [1, 0]];
    let mut no_publish = PAIRED.to_vec();
    no_publish.remove(2);
    let mut no_reuse_guard = PAIRED.to_vec();
    no_reuse_guard.remove(7);
    assert!(
        explore(&no_publish, flags).counterexample.is_some(),
        "can see uninitialized data"
    );
    assert!(
        explore(&no_reuse_guard, flags).counterexample.is_some(),
        "a faster wave can overwrite the prior iteration's inputs"
    );
}
