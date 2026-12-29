# Polynomial sampler using only additions

Calculate polynomials iteratively using only addition operations and fixed
memory. Essentially Babbage's difference engine algorithm (Rederived by the
authors over a coffee at CCC 2023).

The initial register values have to be calculated given the original polynomial,
after that next values are calculated just updating N+1 (N=degree of Polynomial)
registers. The resolution of these registers can be chosen to fit the accuracy
requirements and memory constraints.

This [short paper](docs/difference-engine.pdf) describes the idea.

## Implementation in C++

Proof-of-concept in `iterative-polynomial-sampler.cc`.

It is done as self-compiling C++ script for ease of use:

```
./iterative-polynomial-sampler.cc > poly.data
```

Use `gnuplot` to visualize the output and error:

```
./iterative-polynomial-sampler.cc > poly.data && ./plot-poly.gp
```

![Gnuplot output](img/example.png)

## Implementation in Rust

Essentially a transcript of the c++ code to Rust, including a similar
script-like self-compile (thanks [Gemini](https://gemini.google.com)):


```
./iterative-polynomial-sampler.rs > poly.data && ./plot-poly.gp
```

## Implementation in Common Lisp

There are two standalone Common Lisp implementations (run via `sbcl`), both
producing the same `gnuplot`-compatible output.

### Minimal (`defstruct` + plain functions)

A straightforward, minimal implementation without CLOS in
`iterative-polynomial-sampler-0.lisp`, supporting Common Lisp's built-in numeric
types (`'double-float`, `'single-float`, and exact `'rational`):

```
./iterative-polynomial-sampler-0.lisp > poly.data && ./plot-poly.gp
```

### Extensible CLOS version (with fixed-point support)

A CLOS implementation (`defclass` / `defgeneric`) in `iterative-polynomial-sampler.lisp`:

```
./iterative-polynomial-sampler.lisp > poly.data && ./plot-poly.gp
```

The sampler separates the register representation from the difference-engine logic
using a small CLOS numeric protocol (`from-hires`, `register-add`, `to-hires`), with
the fixed-point implementation kept in `fixed-point.lisp`. You can experiment with
different high-resolution and register types by changing `*hires-type*` and
`*register-type*` near the top of `iterative-polynomial-sampler.lisp`:

- **Hi-res types (`*hires-type*`)**: `'double-float`, `'rational` (exact arbitrary-precision), `'single-float`
- **Register types (`*register-type*`)**:
  - `'single-float` (32-bit IEEE 754, default)
  - `'double-float` (64-bit IEEE 754)
  - `'rational` (exact rationals, zero drift)
  - `'(:fixed-point :fraction-bits 32 :total-bits 64)` (Q32.32 signed 64-bit fixed-point; `:total-bits nil` uses unbounded integers)
  - `'(:fixed-point :fraction-bits 16 :total-bits 32)` (Q16.16 signed 32-bit fixed-point)

You can also load the file in a Common Lisp REPL (or pass `--eval` to `sbcl`) to compare
configurations without editing the file:

```lisp
(load "iterative-polynomial-sampler.lisp")
(difference-engine:main :hires-type 'rational
                        :register-type '(:fixed-point :fraction-bits 32 :total-bits 64))
```

## Implementation in XLS

There is an implementation as a XLS proc in `iterative_polynomial_sampler.x`

```Rust
proc IterativePolynomialSampler<T: type, DEGREE: u32> { ... }
```

Also the XLS implementation allows to directly execute the test by calling
the exuctable file (should use nixos to pull the xls binaries. See Makefile
for details how the test is executed).

The XLS implementation test uses the same initialization values as the `*.cc`
and `*.rs` implementation, so the output sequence is the same.

```
./iterative_polynomial_sampler.x
[ RUN UNITTEST  ] SamplerTest
I0905 12:43:47.065955   55909 iterative_polynomial_sampler.x:150] start: sending request
I0905 12:43:47.066044   55909 iterative_polynomial_sampler.x:183] 0 16.07000
I0905 12:43:47.066094   55909 iterative_polynomial_sampler.x:183] 1 16.60991
I0905 12:43:47.066135   55909 iterative_polynomial_sampler.x:183] 2 17.13568
I0905 12:43:47.066176   55909 iterative_polynomial_sampler.x:183] 3 17.64737
I0905 12:43:47.066215   55909 iterative_polynomial_sampler.x:183] 4 18.14504
I0905 12:43:47.066253   55909 iterative_polynomial_sampler.x:183] 5 18.62875
I0905 12:43:47.066292   55909 iterative_polynomial_sampler.x:183] 6 19.09856
I0905 12:43:47.066329   55909 iterative_polynomial_sampler.x:183] 7 19.55453
...
[            OK ]
[===============] 1 test(s) ran; 0 failed; 0 skipped.
```
