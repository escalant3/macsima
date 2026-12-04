# Maxima transcripts

`protocol/` holds the independent client behind `docs/MAXIMA_PROTOCOL.md` (`probe.py`) and what it recorded (`session.json`).

Phase 0 recorded 01 to 25; Phase 1 added the scenarios numbered 26 and up, glue mode only,
by running `maxima-spike record` for just those scenarios so the older files stay unchanged.

## Phase 0

Recorded 2026-10-18 on macOS 26.5.1 (arm64) with Homebrew Maxima 5.50.0 (revision 2) on SBCL 2.6.9
(threads: yes), using `maxima-spike record` (`Sources/maxima-spike`). Re-record with
`Tests/Fixtures/transcripts/record.sh` after `swift build`.

- `scenarios/NN-name.scn`: what was sent, one statement per line (directives start with `!`, see the spike's
  header comment). `NAME.raw.scn` / `NAME.glue.scn` run in one mode only.
- `raw/`: plain Maxima over the `-s` socket, no glue Lisp.
- `glue/`: the same after sending `Sources/MaximaKit/Resources/wxMathML.lisp` (wxMaxima 13e4aee) as one `:lisp-quiet` line,
  followed by wxMaxima's setup commands (gnuplot path, interrupt channel, prompt prefix and suffix).

Each scenario runs in a fresh Maxima. Per scenario:

| File | Contents |
| --- | --- |
| `NN-name.txt` | Every byte received on the control socket, verbatim (no CR stripping) |
| `NN-name.sent.txt` | Everything sent, in order; the glue Lisp is shown as a one-line placeholder, signals and interrupt-channel writes as `<!...>` |
| `NN-name.stdio.txt` | Maxima's own stdout/stderr (not the socket): only `Connecting Maxima to server on port N` |

Things to know when using these as test fixtures:

- The auth token is the fixed `PHASE0-TEST-TOKEN`, so `<wxxml-key>PHASE0-TEST-TOKEN</wxxml-key>` appears in every glue file.
- Variable content: the `pid=N` first line, ports, temp-file names under `/var/folders/...`, the
  `Interactive interrupt at #x...` address, and paths under `/Users/diego` (user init file
  `~/.maxima/maxima-init.mac` is loaded and announced in the banner). Tests must not compare these literally.
- Every glue file starts with about 75 KB of setup output: SBCL compiler notes inside `<suppressOutput>`,
  `<wxxml-symbols>` and two `<variables>` blocks. The interrupt scenarios repeat the symbols and variables
  blocks when `integrate` autoloads a package.
- Questions (`asksign`) have no marker in raw mode (the spike moved on after 1.5 s of silence); in glue mode
  they arrive as `<PROMPT><math>...</math></PROMPT>`.
- `23-plot` raw wrote `/tmp/macsima-phase0-plot.png`; glue `wxplot2d` wrote a `maxout_*.png` in Maxima's
  temp folder. Neither image is kept here.

| # | Scenario | Sent |
| --- | --- | --- |
| 01 | plain result | `integrate(sin(x), x);` |
| 02 | `$` terminator | `a:3$`, `a;` |
| 03 | polynomial | `expand((x+1)^5);` |
| 04 | math error | `1/0;`, `2+2;` |
| 05 | syntax error | `x+;`, `2+2;` |
| 06 | user error | `error("custom failure");`, `2+2;` |
| 07 | asksign via integrate | `integrate(1/(x^2+a),x);`, `positive;`, `2+2;` |
| 08 | asksign direct | `asksign(y);`, `pos;`, `2+2;` |
| 09 | solve | `solve(x^2-2=0,x);` |
| 10 | matrix | `matrix([1,2],[3,4]);` |
| 11 | derivative | `diff(sin(x)^2,x);` |
| 12 | infinite sum | `sum(1/k^2,k,1,inf), simpsum;` |
| 13 | limit | `limit(sin(x)/x,x,0);` |
| 14 | float (ARM64 smoke test) | `float(%pi);`, `float(x);`, `float(1/3);` |
| 15 | print, `$` | `print("hello")$` |
| 16 | string | `"a string";` |
| 17 | Taylor series | `taylor(exp(x),x,0,5);` |
| 18 | Greek, root | `%alpha^2+sqrt(2)/2;` |
| 19 | 1D display | `display2d:false$`, `(x+1)^2/y;` |
| 20 | Lisp escape | `:lisp (+ 1 2)`, `2+2;` |
| 21 | interrupt by SIGINT | long `integrate`, wait 3 s, SIGINT to the process group, `2+2;` |
| 22 | interrupt channel (glue only) | long `integrate`, wait 3 s, `interrupt` on the second socket, `2+2;` |
| 23 | plot | raw `plot2d(...,[png_file,...])`; glue `wxplot2d(sin(x),[x,0,%pi]);` |
| 24 | tex | `tex(x^2/2);` |
| 25 | quit | `quit();` (socket closes, no output) |
| 26 | prelude lines (glue only, Phase 1) | `:lisp-quiet (setq $linel 80)` and `*wx-cell-id*` lines with `!send`, then `2+2;`, `3+3;`: no prompt for the prelude |
| 27 | background job (glue only, Phase 1) | cell id `cell-A`, `wx-spawn-async` that prints `done` after 1 s, cell id `cell-B`, `2+2;`, `3+3;`: the `<wxasync>` keeps `cell-A` |
| 28 | more errors (glue only, Phase 1) | `?car(1);` (Lisp error), `error("value is", x^2);` (message as a `math` chunk), `2+2;` |
| 29 | Lisp mode (glue only, Phase 1) | `to_lisp();`, `(+ 1 2)`, `(to-maxima)`, `2+2;` |
| 31 | display forms (glue only, Phase 2) | 47 statements, one per 2D construct: noun sum, product, integrals, limits, derivatives, `at`, `box`, subscripts, conjugate, abs, roots, lists, sets, matrices, operators, Greek, floats, a long expansion |
| 30 | debugger (glue only, Phase 1) | `debugmode(true)$`, `error("x");`, `:top`, `2+2;` |
| 32 | lexing (raw only, Phase 3) | nested comments, `\"` and `\\` in strings, `a\+b`, numbers (`1e3`, `.5`, `1.`, `2b3`, `1.5B-2`, `1.5d0`), `?atom`, `x_1%2`, `if`: what the editor's tokenizer follows |
| 33 | long outputs (glue only, Phase 3) | 12 outputs wider than a window: expansions, a long list, a rational function, the roots of a cubic, an integral, `sin` of a polynomial, a Taylor series, a 2×30 matrix, an equation, a `block` definition, a product, powers of `sqrt(2)`: line breaking |
| 34 | plots and animations (glue only, Phase 3) | `with_slider`, `wxanimate` with `wxanimate_framerate:5`, `wxdraw2d`, then `wxplot_usesvg:true` and an SVG `wxplot2d` and `wxdraw2d`, `with_slider_draw` (lists its `.gnuplot` and `.data` files among the frames): the `slide` tag; frame files in the order shown |
| 35 | subscripts (glue only, 2026-11-04) | `h_asc;`, `v_0;`, `x_1;`, `f_x(y);`, `pochhammer(x,k);`, `legendre_p(n,x);`, `derivabbrev:true$`, `'diff(f(x),x);`, `x[1];`: every one prints as `munder`, a subscript in wxMaxima |
| 36 | label annotations (glue only, 2026-12-04) | `rat`, `taylor`, `[rat(x+1), 2]`, `intopois` and their opposites: the label text reads `(%o2)/R/`, `/T/`, `/P/` (Maxima's `checkrat`, also for a CRE inside a list); `altCopy` stays `%o2` |

## Interrupts

`interrupts/question-twice.txt` is what Maxima 5.50.0 sent for `asksign(y); 3;`, SIGINT while the question waited,
then `2+2;`, without the startup output (recorded 2026-12-02 in 1 of about 190 runs under load). SBCL sent the
question's bytes twice. `SessionReplayTests` replays it.

## Help replies

`help/` holds the replies of `macsima-help` (`Sources/MaximaKit/Resources/macsima.lisp`) for `integrate`, `diff`,
`:=` and `nosuchtopic`, as `<macsima-help>` tag contents, recorded 2026-10-20 from Homebrew Maxima 5.50.0 by
`HelpIntegrationTests` with `MACSIMA_RECORD_HELP=1`, and for the section `Nouns and Verbs` (2026-12-03). `HelpTests` parses them offline.

## Variable replies

`variables/` holds the replies of `macsima-values` and `macsima-variable-names` (macsima.lisp) after the
statements in `VariablesFixtures.setup`, recorded 2026-10-20 from Homebrew Maxima 5.50.0 by
`VariablesIntegrationTests` with `MACSIMA_RECORD_VARIABLES=1`. `names.txt` starts with `draw_command`, set by
the recording user's `maxima-init.mac`; the tests only check the names they set.
