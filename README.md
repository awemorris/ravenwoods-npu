# Ravenwoods NPU

A small NPU for inference that runs a trained Transformer and finishes every frame within a fixed time. Its size is calculated from the deadline.

**This is work in progress.** In simulation, the RTL runs small jobs from beginning to end and gives the same output as the reference calculation. Nothing has been measured on an FPGA yet.

Start here: [Technical Report 01, Design Principles (PDF)](technical-reports/01-design-principle/report.pdf)

| Directory | Contents |
| --- | --- |
| [`technical-reports/`](technical-reports/) | Reports on the design and its progress; `theorems/` has the proofs (by hand and in Lean 4) |
| [`rtl/`](rtl/) | Verilog RTL and its tests |
| [`model/`](model/) | Reference calculation, and programs that make plans and weight images |
| [`tools/`](tools/) | A script to synthesize single modules with Vivado |

## Checking the proofs

```sh
cd technical-reports/theorems/lean && lake build
cd ../lean-mathlib && lake exe cache get && lake build   # Mathlib, about 8 GB of disk
```

## License

[zlib License](LICENSE)
