# RTL

- `ttb/`: the NPU (version 3.6). The tests are in `ttb/tb/`.
- `lib/lib-v003-ultrascale+/`: copies of the library modules that it uses, from [lumiere-gpu](https://github.com/awemorris/lumiere-gpu).
- `ttb` in the names of the modules stands for Tensor Tile Block, the name of this circuit inside an SoC.

## Tests

They need Verilator 5, Python 3, numpy and xz.

```sh
make -C rtl/ttb/tb lint lint2 lint3 lint4 lint5 lint5b lint6 lint7
make -C rtl/ttb/tb unit2 test test2 test3 test4 test5 test5b test6 test7
make -C rtl/ttb/tb negcheck negcheck2 negcheck3 negcheck4
```

`negcheck` tests whether errors that were made on purpose are noticed. Everything together takes more than an hour and more than 10 GB in `build/`.

`ttb/tb/ttb_vec*.py` make the test vectors, and `../model/path.py` makes the images of complete jobs. `ttb/tb/flow/` holds vectors recorded at the ports of one tile inside the array.

## Synthesis

`../tools/ooc.sh` synthesizes and places a single module with Vivado, out of context.
