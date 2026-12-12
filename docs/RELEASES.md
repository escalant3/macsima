# Releases

Since 0.3, work is planned as features that ship in a release, not as phases. Each release lists its features
here while it is in progress; the release notes (`docs/RELEASING.md`) are written from this list. Gaps against
wxMaxima stay in `docs/PARITY.md`.

## Next

- **Evaluate and stay** (done 2026-12-07). ⌘Return (Cell › Evaluate Cell and Stay) runs the cell and leaves the
  cursor in it, to edit and run a block again while debugging. Shift+Return still moves on, as in wxMaxima.
- **Find in the manual panel** (done 2026-12-02). A find field under the manual's search field marks every match on
  the page, in prose and examples, and steps through them (Return, ⌘G, ⌘⇧G). ⌘⇧F goes there from anywhere, ⌘F while
  the focus is in the panel. It searches the page shown, not the whole manual.
- **Contents panel** (done 2026-12-02). Clicking a heading puts it at the top of the worksheet, with its section
  below it. Before, a heading further down ended at the bottom edge.
- **Following the evaluation** (done 2026-12-02). Evaluate All Cells scrolls along with the cells as they run, as
  wxMaxima does. A question comes into view with the keyboard in its answer field, also after Shift+Return, and a
  folded section opens for it. Scrolling, typing or going to another cell stops this; the status bar then says
  Maxima is asking a question, with Go to Question, or offers Follow Evaluation (also in the Maxima menu).
- **What runs now** (done 2026-12-02). The bars of cells waiting to run are outlines, the running cell's is green and
  one asking a question is yellow; the statement Maxima works on is highlighted. While another app is in front, a
  notification says when Maxima asks a question, stops at an error or finishes (Settings › Worksheet).
- **Completing file names** (done 2026-12-02). Inside a string, Esc completes file and package names: `load("dra`
  offers Maxima's packages and the files in the worksheet's folder, `demo("` the demos, other strings any file.
- **Working directory** (done 2026-12-02). Maxima works in the worksheet's folder, as with wxMaxima, so
  `load("mine.mac")` finds a file next to the worksheet. An untitled worksheet works in the home folder.
- **Commands on a result** (done 2026-12-02). The context menu of a math output works on the selected part, or all of
  it: To Float, Simplify, Factor and Expand run in a new cell below; Solve…, Substitute…, Integrate…, Differentiate…
  and the plots insert the command, ready to fill in. A name can be added to the Variables panel.
- **Appearance settings** (done 2026-12-02). Settings › Appearance: light, dark or the system's look, and the colours of
  comments, strings, numbers, keywords, Maxima's names and Lisp in code cells, for light and for dark.
- **Deeper headings and page breaks** (done 2026-12-02). The Cell menu inserts subsubsections (⌘5), headings 5 and 6
  (⌘6, ⌘7) and page breaks, and Change Cell Type offers the deeper headings. Their font sizes now differ.
- **Extending a math selection** (done 2026-12-02). Shift-click selects from what was selected to the pointer.
- **Completing units** (done 2026-12-02). With ezunits loaded, Esc after a backquote (``5 ` kilo``) completes units.
- **Maxima's options** (done 2026-12-02). Settings › Maxima takes command-line options, for instance
  `-X '--dynamic-space-size 4000'` for more memory, and shows the folder of the startup files.
- **Interrupting twice** (done 2026-12-02). A second press of Interrupt right after the first no longer reaches Maxima,
  where it could leave it hanging. A question interrupted with SIGINT is no longer shown twice.
- **Manual sections wrap** (done 2026-12-03). Pages such as Nouns and Verbs show their text as paragraphs that fit the
  panel, not as examples to scroll sideways. Numbered lists and option lists wrap too. Examples and tables keep their
  lines, and the wide ones still scroll.
- **Help for embedded plots** (done 2026-12-03). F1 on `wxplot2d`, `wxdraw3d`, `wxhistogram` and the other functions
  that draw in the worksheet opens the manual's page for the function they call (`plot2d`, `draw3d`, `histogram`).
- **Rational and series labels** (done 2026-12-04). Output labels show Maxima's mark after them, as in wxMaxima:
  `(%o2)/R/` for a result in canonical rational form (`rat`), `/T/` for a Taylor series, `/P/` for a Poisson
  series. Copies and HTML and LaTeX exports keep it.
- **Clicks near a symbol's edge** (done 2026-12-12). A click or Shift-click in math within a point of a symbol's right
  edge selected the next symbol too (`d+` for `d`).
- **`.wxmx` files** carry local times inside, not UTC (done 2026-12-02).

### Checks before this release

By hand, on a build of `main`: the key scripts can't see or do these. Tick them off here; step 1 of "Each release"
in `docs/RELEASING.md` waits for them.

- [ ] **Notifications** (best with a Developer ID signed build; macOS may refuse an ad-hoc one). Run
  `for k thru 10^8 do sin(0.5); asksign(x);` and switch to another app: macOS asks for permission the first time,
  the Dock icon bounces, the banner shows, and a click on it opens the worksheet at its question. Also the notices
  for an error and for a finished run, and none with the setting off (Settings › Worksheet). Then set the "Following
  the evaluation" row in `docs/PARITY.md` to done.
- [ ] **Looks**, in light and dark mode: the bars of waiting, running and asking cells, the running statement's
  background, and the status bar while a question waits.
- [ ] **Scrolling away** with the trackpad during Evaluate All stops the following; Follow Evaluation and Go to
  Question in the status bar (clicked) pick it up again.
- [ ] **File names** in a worksheet in Documents or Desktop: macOS may ask once for access to the folder at the first
  Esc in a string. Save As to another folder moves the working directory: `load` finds a file there.
- [ ] **Commands on a result**: select part of an output with the mouse and use the context menu (the key script acts on
  whole outputs only).
- [ ] **Settings › Maxima**: how the options field and Startup files look; Show in Finder opens `~/.maxima`.
- [ ] **Settings › Appearance**: how the tab looks; pick a colour with the wells; Use Standard Colors; math and open
  windows follow Light and Dark.
- [ ] **Headings**: the sizes of subsubsection, heading 5 and heading 6 next to each other and to text.
- [ ] **Shift-click in math**: click one term of a sum, Shift-click another; also across a broken line and in a matrix.
- [x] **UI tests** (`Tests/UITests/README.md`): run 2026-12-12. 16 of 17 passed; `testSelectInsideMath` found the click
  bug above and passed on its own after the fix.

## 0.4.1 (2026-11-12)

- **Subscripts** (done 2026-11-04). Names the glue prints as subscripts (`h_asc`, `v_0`, `f_x(y)`, `P_n(x)`,
  `pochhammer`, abbreviated derivatives) are drawn as subscripts, as wxMaxima draws them, not as under-scripts.

## 0.4 (2026-11-03)

- **Selecting inside math** (done 2026-11-01). Click a symbol in an output to select it, click again for
  the part around it, or drag across terms or matrix entries; ⌘C copies the part as Maxima input, and the
  context menu copies it as LaTeX, MathML or an image. Outputs stay images: the renderer also measures
  where each part sits. Replaces the click-to-select live view. Details and gaps in `docs/PARITY.md`.
- **Arrow keys stop on outputs** (done 2026-11-01), as in wxMaxima 26.09. ↑ and ↓ stop on each result, printed
  message and error; Return goes into a result, Esc back out, ← → between parts, ⇧← ⇧→ grow a run, arrows
  step through a matrix and ⇧ grows a block. ⌘C copies what is selected, an error's message included.
  Settings › Worksheet › Arrow keys skip output restores the old behaviour. Cell › Go to Next Input (⌥⌘↓)
  and Go to Previous Input (⌥⌘↑) jump between inputs without stopping on outputs (not in wxMaxima).
- **Greek letters and symbols** (done 2026-11-03). ⌃G, then a letter, types a Greek letter (a α, q θ, w ω;
  Shift for capitals), in any cell. The names of wxMaxima's Esc-sequences complete with Esc: `inf` offers ∞.
  View › Symbols (⌥⌘4) shows every letter and symbol with its key, and a click types it. Esc stays Complete
  Word, so wxMaxima's Esc `alpha` Esc is not used. Details and gaps in `docs/PARITY.md`.

## 0.3 (2026-11-01)

The first shared release: a notarized DMG with Sparkle updates (`docs/PHASE4_REPORT.md`).
