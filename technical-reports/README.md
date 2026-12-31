# Technical reports

Progress reports on the Ravenwoods NPU, in the order in which they were written. They follow the manner of the technical reports of Japanese research meetings (*kenkyukai*): work in progress, written up before it becomes a paper, in order to receive advice. They are not peer reviewed, and comments are welcome. If an idea turns out to be wrong, the old report stays as it is, and a new one says what has changed.

| No. | Title | Contents |
| --- | --- | --- |
| [01](01-design-principle/) | Design Principles ([PDF](01-design-principle/report.pdf)) | From the deadline of a frame to the array, the clock and the FIFO; the structure; the state of the work |

Later reports will cover the implementation (synthesis, measurements on an FPGA) and corrections to the principles.

[`theorems/`](theorems/) holds the proofs behind the reports:

- [`lean/`](theorems/lean/) and [`lean-mathlib/`](theorems/lean-mathlib/): proofs in Lean 4 (the first does not need Mathlib)
- [`theorem4-proof.md`](theorems/theorem4-proof.md) and [`sizing-proof.md`](theorems/sizing-proof.md): proofs by hand and the list of formulas (in Japanese)
- [`checks/`](theorems/checks/): programs that evaluate the formulas and compare them with simulations (Python 3 only)
