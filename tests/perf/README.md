# The perf lane

How fast and how lean helder shows real pages, against Chromium on the
same pages: `bun run test perf`. On demand and nightly, not in the per-push
gate.

    bun run test perf                       every page of tests/pages, 3 runs each, helder and Chromium
    PERF_PAGES=rows,zen-221 bun run test perf
    PERF_RUNS=1 PERF_CHROME=0 bun run test perf     quick: helder alone, once
    PERF_LOW=1 bun run test perf            on the efficiency cores (below)
    node tests/perf/perf.mjs bin/perf/macos-arm64/PerfWindow rows   the built program, one page

Results: `bin/perf/<normal|low>/results.md` (the table) and `results.json`.

## What runs

The pages are tests/pages (frozen, offline; the HTML Standard cached in
bin/pages). Each runs in helder's window (PerfWindow.hx, in the background:
HELDER_BACKGROUND=1, no focus taken, the cursor never moved) and in
Chromium (chrome.mjs: Playwright, its new headless mode, the page served
from 127.0.0.1, the same window size and device scale). tests/perf/script.json
is the script both play, a step a frame:

- **load** to the first frame, then laid out whole (as a browser's load is);
- **wheel**: a mouse's notches, glided;
- **trackpad**: a swipe with its momentum, as macOS sends it (phases);
- **thumb**: the scrollbar's thumb dragged down, then Option-presses on the
  track (jumps). Headless Chromium has no scrollbar: the same offsets, set;
- **hover**: the pointer swept over the viewport;
- **resize**: the window's edge dragged in, a step a frame, and back;
- **type**: a click in the first text field at the page's top, a key a frame;
- **wheel-busy**, **trackpad-busy** (helder only): the same while the
  program sleeps 50 ms a frame, so that the compositor draws in between.

helder's input goes the system's way: each event routed to the compositor
first (Window.routed), then to the window (UiWindow.handle).

## What it records

Per phase: each frame's wall time (p50/p95/max; frames over 25 ms are
missed frames at 60 Hz); the main thread's CPU time a frame (helder: the
thread's CPU clock; Chromium: CDP's TaskDuration), split into style, layout
and paint where each says; collections, the longest pause (helder: the
collector's records; Chromium: V8's MinorGC/MajorGC trace events), bytes
allocated (helder), RSS at the phase's end. Memory after load and after
the interactions: helder's live heap after a full collection and its RSS;
Chromium's JS heap after a collection, its renderer's plus GPU process's
RSS (what helder's one process does), and all its processes'.

**The flash check, a hard gate (budget 0 on every page):** a frame the
compositor drew where a tiled scroller showed past its tiles (blank), a
frame the program drew where what is seen is not laid out (unlaid), and,
in the down-only phases, an offset going back.

## Budgets

tests/perf/budgets.json: helder's numbers today, with room for noise
(times 1.5, memory 1.15 to 1.25), so that a regression fails; Chromium's
are the target, in the table beside them and in ENGINE.md.
`PERF_BLESS=1` writes them again (from a quiet machine, 3 runs).

## Low power

`PERF_LOW=1` runs the whole lane under `taskpolicy -c background`: macOS
clamps the processes (and their children: the programs and Chromium) to
background QoS, which puts their threads on the efficiency cores at
their lower clocks, with throttled I/O. On this M4 (4 performance, 6
efficiency cores) a CPU-bound loop takes about 1.5 times as long. It is a
stand-in for a weaker CPU only: the GPU, memory bandwidth and the display
are the same, and a phone's or an old laptop's GPU is the likelier limit
for drawing. helder's wasm build in a browser is owed.
