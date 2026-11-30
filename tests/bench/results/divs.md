# Plain divs in a window's document

tests/bench/divs/DivBench.hx (`bun run test bench divs`), 2026-11-30, a Mac (arm64), 1,000 rows (4,001 elements, 12,003 boxes) styled by a CSS module, the median of 3 runs. Each frame drawn offscreen on the GPU and read back: the draw column is mostly the read back.

| operation | frame ms (median of runs) | update | draw (GPU + read back) | engine: restyle + layout + paint |
| --- | ---: | ---: | ---: | ---: |
| load to the first frame | 60.58 | 15.89 | 41.48 | 0 + 15.78 + 0.28 |
| a row's text changed | 2.88 | 0.44 | 2.42 | 0.43 + 0 + 0.18 |
| rows hovered | 2.14 | 0.01 | 2.11 | 0.01 + 0 + 0.21 |
| a row's class toggled | 2.14 | 0.02 | 2.12 | 0.01 + 0 + 0.22 |
| scroll, 100 px a frame | 1.93 | 0 | 1.92 | 0 + 0 + 0 |
| resize 800 ↔ 700 wide | 2.15 | 0.01 | 2.14 | 0 + 0 + 0.27 |
| 1,000 rows added | 47.58 | 43.63 | 3.48 | 31.43 + 6.26 + 0.43 |

Live heap: 14.4 MB after load, 35.5 MB with 2,000 rows. The program: 8.3 MB natively.

Gaps:

- A window resize back to a width seen before did not lay the document out again (helder.ui's layout cache answered the node's size): fixed, DocumentNode.settle.
- The document is one helder.ui node and one layer: a change to one row records the visible part of the document again (paint ~0.2 ms here), where helder.ui's nodes recorded and damaged the changed node alone.
- Rows added: 31 ms of restyle for 4,000 elements (the matcher on every element), the closed-world styles' target (item 3.2).

## Closed world (helder.ui nodes)

2026-11-30, after closed-world styles: the bench's module is all StyleModule holds, so the document is shown as helder.ui nodes (HtmlNodes) with no cascade; `OPEN=1` builds the cascade's (HtmlOpen). One run each, update and frame ms:

| operation | closed: update | closed: frame | open: update | open: frame |
| --- | ---: | ---: | ---: | ---: |
| load to the first frame | 22.57 | 88.52 | 15.35 | 72.09 |
| a row's text changed | 0 | 2.52 | 0.55 | 3.49 |
| rows hovered | 0 | 2.50 | 0.02 | 3.11 |
| a row's class toggled | 0 | 2.58 | 0.02 | 3.00 |
| scroll, 100 px a frame | 0 | 2.58 | 0 | 2.55 |
| resize 800 ↔ 700 wide | 0.81 | 3.71 | 0.20 | 3.54 |
| 1,000 rows added | 37.18 | 40.29 | 32.24 | 36.24 |

The closed world's update for a change is ui's (layout and paint per node, at draw); its load and resize lay out 12,003 nodes through NodeBoxes, slower than the engine's own boxes, and its mount allocates more (17.5 MB against 5.5 MB): the next layout and allocations pass. Live heap with 2,000 rows: 51 MB closed, 32 MB open.

## Against GPUI

tests/bench/gpui (`cargo test --release -- --nocapture`, gpui 0.2.2 from crates.io, runtime shaders), the same 1,000 rows and operations, 2026-11-30 on the same Mac, both release builds. GPUI's test platform lays out and paints into a scene without a GPU: its numbers compare with helder's engine column (DocumentNode's restyle, layout and paint recording), not with the frame column, which adds the GPU's draw and its read back. GPUI renders and lays out the whole view each frame (immediate mode), so a one-row change costs a full frame there.

| operation | helder: engine (update) | helder: frame with GPU draw and read back | GPUI: layout and paint into a scene |
| --- | ---: | ---: | ---: |
| load to the first frame | 15.25 | 73.39 | 18.3 |
| a row's text changed | 0.55 | 3.46 | 15.0 |
| rows hovered | 0.01 | 2.73 | 14.9 |
| a row's class toggled | 0.01 | 2.74 | 15.0 |
| resize 800 ↔ 700 wide | 0.18 | 3.43 | 14.9 |
| 1,000 rows added | 35.77 | 40.39 | 34.4 |

helder's load leaves out the markup's mount (~2 ms); GPUI's includes opening the test window.

## Counter binary (macOS arm64, release)

| | with symbols | stripped |
| --- | ---: | ---: |
| helder, dom (d9ae1f319) | 7,994,720 | 7,603,760 |
| helder, main's baseline (helder.ui's own nodes) | 5,740,992 | |
| GPUI 0.2.2 (tests/bench/gpui/src/counter.rs) | 5,610,960 | 4,338,224 |
