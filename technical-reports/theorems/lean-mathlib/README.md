# Lean proofs with Mathlib

The continuous theorems, and the comparison with the clocked form.

- Lean 4.37.1 (`lean-toolchain`; commit 6be762c4573d467cf3159beda61a8e74cc269a36)
- Mathlib v4.37.1, commit 58f6e1abecd1dd1ec62c854c5c1d0aa266502bcf. This and the
  commits of the packages it needs are fixed in `lake-manifest.json`.

## Build from a clean checkout

Install [elan](https://github.com/leanprover/elan), which reads `lean-toolchain`,
or put the `bin` directory of Lean 4.37.1 on `PATH`. Then, in this directory:

```sh
lake exe cache get    # downloads the compiled Mathlib; about 8 GB of disk
lake build
lake env lean PrintAxioms.lean > axioms.txt   # makes axioms.txt again
grep -rnwE 'sorry|admit|native_decide|axiom' RavenwoodsNpuMathlib   # prints nothing
```

Do not run `lake update`: it may change the fixed commits. `axioms.txt` is the
saved output. Only the standard axioms `propext`, `Classical.choice` and
`Quot.sound` may appear in it.

## Theorems

The document is `../theorem4-proof.md`. It numbers tasks from 1; the
Lean files number them from 0. `Continuous4` and `Clocked` are namespaces.

| Document | Lean | File |
| --- | --- | --- |
| Lemma of section 3 | `Continuous4.cum_diff_le`, `gap_le` | `Progress.lean`, `Theorem4.lean` |
| Theorem 4, (a) ⇔ (b) ⇔ (c) | `Continuous4.theorem4`; for repeating frames `theorem4_periodic` | `Theorem4.lean` |
| The weights must grow without bound | `Continuous4.unbounded_is_needed` | `Theorem4.lean` |
| Proposition 5 | `Continuous4.proposition5`, `sigma_is_enough` | `Theorem4.lean` |
| Corollaries 1 to 4 | `Continuous4.corollary1` to `corollary4` | `Corollaries.lean` |
| Section 7, the example | `Continuous4.ex_S0`, `ex_S2`, `ex_S4` | `Examples.lean` |
| Theorem 4D, with real amounts | `Clocked.theorem4D` | `Proposition6.lean` |
| Proposition 6 | `Clocked.proposition6` | `Proposition6.lean` |
| Theorem 9, the sizing rule | `Sizing.theorem9` | `Sizing.lean` |
| Theorem 9, the least time, the excess, the recursion | `Sizing.theorem9_least`, `theorem9_excess`, `theorem9_recursion` | `Sizing.lean` |
| An example in which the assumptions of theorem 9 hold | `Sizing.ex_frame_*` | `SizingExamples.lean` |
| Theorem 10, the count, equations (12) and (13) | `Supply.window_count`, `supply_alone`, `supply` | `Supply.lean` |
| The time that periodic events take | `Supply.timed_periodic` | `Supply.lean` |
| Theorem 10, the promise of theorem 9 in cycles | `Supply.promise` | `Supply.lean` |
| Theorem 9 in seconds, equations (20) to (25) | `Supply.rule_seconds`, `least_seconds`, `excess_seconds`, `recursion_seconds` | `Supply.lean` |
| An example in which the assumptions of theorem 10 hold | `Supply.ex_*` | `SupplyExamples.lean` |

Theorems 9 and 10 are explained in `../sizing-proof.md`. They use the
machine of `../lean`, which this package takes as a local package
(`lakefile.toml`). The equation numbers in the table are those of `../sizing-proof.md`.

## Definitions to read

Lean checks the proofs. That the statements mean what the document says rests on
these definitions, which a reader has to check.

- `Progress.lean`: `cum` (`cum_unique` proves that the properties in the document
  determine it)
- `Theorem4.lean`: `IsSchedule`, `Causal`, `Stored`, `Speed`, `CondA`, `CondB`,
  `ratio`, `CondC`, `Unbounded`, `Periodic`, `tau`, `sigma`
- `Corollaries.lean`: `gap`, `minStorage`
- `Proposition6.lean`: `total`, `span`, `released`, `FirstArrival`, `Valid`,
  `Fits`, `Condition`, `IsMinStorage`, `runs`, `contStorage`, `largest`
- `Sizing.lean`: `Frame`, `Frame.used`, `Frame.need`, `Frame.plant`, `Frame.Ok`,
  `Promise`, `Frame.cycles`, `Frame.bytes`, `Frame.S0`, `Frame.excess`, `Runs`,
  `EndsBy`, `Frame.Times`
- `Supply.lean`: `Memory`, `Memory.Ok`, `Memory.Jy`, `Memory.u`, `Memory.κ`,
  `Memory.B'`, `Memory.lam'`, `Memory.B`, `Memory.lam`, `Bus`, `Bus.At`,
  `Bus.Ok`, `Joined`, `EndsBySeconds`, `S0s`, `TimesSeconds`

The clocked definitions of `Proposition6.lean` are those of `../lean` with real amounts. That the two
versions agree is meant to be read off; it is not a theorem here.
