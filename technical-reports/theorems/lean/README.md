# Lean proofs without Mathlib

The clocked theorems: tasks, cycles and amounts are natural numbers.

- Lean 4.37.1 (`lean-toolchain`; commit 6be762c4573d467cf3159beda61a8e74cc269a36)
- No other package.

## Build from a clean checkout

Install [elan](https://github.com/leanprover/elan), which reads `lean-toolchain`,
or put the `bin` directory of Lean 4.37.1 on `PATH`. Then, in this directory:

```sh
lake build
lake env lean PrintAxioms.lean > axioms.txt   # makes axioms.txt again
grep -rnwE 'sorry|admit|native_decide|axiom' RavenwoodsNpu   # prints nothing
```

`axioms.txt` is the saved output. Only the standard axioms `propext`,
`Classical.choice` and `Quot.sound` may appear in it.

## Theorems

The document is `../theorem4-proof.md`. It numbers tasks from 1; the
Lean files number them from 0. So `need k`, `rel k` here are ν_{k+1}, ρ_k there.

| Document | Lean | File |
| --- | --- | --- |
| Theorem 4D | `theorem4` | `Theorem4.lean` |
| No schedule is ahead of the greedy one | `greedy_first`, `greedy_is_enough` | `Theorem4.lean` |
| Lemma 7 | `lemma7`, `lemma7_min` | `Theorem4E.lean` |
| Theorem 4E | `theorem4E` | `Theorem4E.lean` |
| 4D is a special case of 4E | `theorem4D_of_4E` | `Theorem4E.lean` |
| Theorem 4E when the space of a task can be used `v` cycles after its end | `theorem4E_visible` | `Visibility.lean` |
| Theorem 4F, 1 (never overflows) | `theorem4F_1` | `Theorem4F.lean` |
| Theorem 4F, 2 (never stops) | `theorem4F_2`; the ends: `theorem4F_2_starts` | `Theorem4F.lean` |
| Theorem 4F, 3 (all tasks end) | `theorem4F_3` | `Theorem4F.lean` |
| Theorem 4F, 4 (monotone) | `theorem4F_4`; against no limit: `theorem4F_4_open` | `Theorem4F.lean` |
| Small examples, and false converses | `ex_*` | `Examples.lean` |
| An example with a delay of 2 cycles, in which nothing is there at the start | `ex_latency_*` | `Examples.lean` |
| Theorem 7 (how late a task can be) | `theorem7` | `Lateness.lean` |
| Theorem 8 (a better plant is never later) | `theorem8` | `Lateness.lean` |
| Examples for 7 and 8 | `ex_tight_*`, `ex_total_*` | `LatenessExamples.lean` |

Theorems 7 and 8 are explained in `../sizing-proof.md`, which numbers from 0
as the Lean files do.

## Definitions to read

Lean checks the proofs. That the statements mean what the document says rests on
these definitions, which a reader has to check.

- `Theorem4.lean`: `sum`, `released`, `FirstArrival`, `Valid`, `Fits`, `Condition`
  (and `greedy`, for the statements about the greedy schedule)
- `Theorem4E.lean`: `ended`, `FirstReady`, `ValidE`, `FitsE`, `ConditionE`,
  `group`, `MinStorage`
- `Visibility.lean`: `FitsV`, `ConditionV`
- `Theorem4F.lean`: `Plant`, `Plant.Good` (the assumptions), `State`, `before`,
  `State.done`, `State.limit`, `State.free`, `State.issue`, `step`, `run` (the
  machine), `issued`, `done`, `Stops`, `StartsAt`, `Completes`, `NeverStops`,
  `Plant.supply`, `Plant.delivered`
- `Lateness.lean`: `Keeps` (the promise of the supply), `Limits`, `NotWorse`

In `Plant`, what was requested before cycle `g t` is delivered by cycle t. So the
g(t) of the documents is `g t - 1` here, and `g t = 0` means that nothing has
been delivered yet.

`issued_eq` and `started_succ` prove that the machine satisfies the equation of
the loader and the rule for the start of a task. `neverStops_iff_last` proves
that `NeverStops` is about the cycles up to the end of the last task.

The theorems are about these definitions. They say nothing about a particular
circuit until it is shown to follow the same rules.
