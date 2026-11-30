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
