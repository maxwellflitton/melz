# core_wrappers/golang

The Go module over `libcomb`, package `comb`. It needs cgo.

```sh
scripts/wrappers/golang/build.sh   # fills lib/ from dist/core/
scripts/wrappers/golang/test.sh    # both link modes
```

`lib/` is git-ignored, so the default link works only from a checkout. With
`-tags comb_system` it links a system `libcomb` instead.

`comb.h` is a copy of `core/include/comb.h`; `test.sh` fails if they differ.

Usage is in the book: `book/src/wrappers/golang.md`. The contract it meets is in
[../README.md](../README.md).
