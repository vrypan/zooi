# zooi Benchmark History

All measurements below were run on the same machine with the same benchmark
harness (`bench/benchmark.zig`) and compiler:

- **Compiler:** Zig `0.17.1` (`-Doptimize=ReleaseFast`)
- **Target:** `aarch64-macos`
- **Sampling:** 7 samples per workload, warmed buffers, output to `/dev/null`
- **Historical builds:** `v0.3.0`, `v0.3.1`, and `v0.3.2` originally targeted
  Zig `0.16.0` and were compiled under Zig `0.17.1` with mechanical syntax-only
  shims (no algorithmic changes) so compiler differences do not skew the
  comparison.

| Release | Commit | `zunic` | Key changes |
|---|---|---|---|
| `v0.3.0` | `db7e25f` | `0.2.0` | Initial `zunic` adoption for wrapping |
| `v0.3.1` | `e541c62` | `0.2.1` | `zunic` patch upgrade |
| `v0.3.2` | `d7a75b4` | `0.3.1` | Migrated to `zunic` `text` API |
| `v0.4.0` | `bbde9aa` | `0.6.0` | Zig 0.17, POSIX APIs, benchmark harness |
| `main` | `6b0f201` | `0.6.1` | 16 B inline `Cell`, SGR/CUP compaction, no-op `present()` skip, per-row dirty bounds, `zunic` `Text.wrap()` delegation |

---

## Frame Rendering (`median us/frame`)

| Case | Size | `v0.3.0` | `v0.3.1` | `v0.3.2` | `v0.4.0` | `main` (`6b0f201`) | `v0.3.0 → main` |
|---|---|---:|---:|---:|---:|---:|---:|
| `full_ascii` | 24 × 80 | 37.179 | 37.322 | 29.798 | 23.311 | **18.851** | **1.97×** |
| `full_unicode` | 24 × 80 | 52.885 | 53.951 | 18.889 | 15.726 | **13.353** | **3.96×** |
| `unchanged` | 24 × 80 | 32.357 | 32.859 | 24.826 | 19.156 | **13.458** | **2.40×** |
| `selection` | 24 × 80 | 33.174 | 33.366 | 25.211 | 19.635 | **14.299** | **2.32×** |
| `full_ascii` | 60 × 200 | 230.316 | 230.918 | 188.784 | 144.401 | **113.917** | **2.02×** |
| `full_unicode` | 60 × 200 | 330.946 | 332.016 | 120.753 | 92.818 | **76.715** | **4.31×** |
| `unchanged` | 60 × 200 | 198.978 | 198.493 | 159.048 | 118.646 | **85.131** | **2.34×** |
| `selection` | 60 × 200 | 199.478 | 200.371 | 161.921 | 117.479 | **88.213** | **2.26×** |

### Emitted Bytes per Frame

| Case | Size | `v0.3.0`–`v0.4.0` | `main` (`6b0f201`) | Delta |
|---|---|---:|---:|---:|
| `full_ascii` | 24 × 80 | 2108.0 | **2059.0** | -2.3% |
| `full_unicode` | 24 × 80 | 3068.0 | **3019.0** | -1.6% |
| `unchanged` | 24 × 80 | 29.0 | **0.0** | -100% |
| `selection` | 24 × 80 | 226.0 | **204.0** | -9.7% |
| `full_ascii` | 60 × 200 | 12440.0 | **12319.0** | -1.0% |
| `full_unicode` | 60 × 200 | 18440.0 | **18319.0** | -0.7% |
| `unchanged` | 60 × 200 | 29.0 | **0.0** | -100% |
| `selection` | 60 × 200 | 466.0 | **444.0** | -4.7% |

---

## Unicode Wrapping (`median us/input`, ~16 KiB @ 80 cols)

| Corpus / Mode | `v0.3.0` | `v0.3.1` | `v0.3.2` | `v0.4.0` | `main` (`6b0f201`) | `main` MiB/s | `v0.3.0 → main` |
|---|---:|---:|---:|---:|---:|---:|---:|
| `ascii/cell` | 270.282 | 270.168 | 166.780 | 140.607 | **120.157** | 130.4 | **2.25×** |
| `ascii/word` | 526.028 | 524.309 | 244.945 | 207.100 | **2.536** | **6177.1** | **207.4×** |
| `cjk/cell` | 290.502 | 296.903 | 78.920 | 75.108 | **60.101** | 260.7 | **4.83×** |
| `cjk/word` | 487.564 | 487.883 | 107.320 | 99.240 | **41.844** | 374.5 | **11.65×** |
| `emoji_combining/cell` | 223.668 | 224.294 | 66.133 | 56.671 | **49.505** | 316.7 | **4.52×** |
| `emoji_combining/word` | 372.838 | 375.219 | 92.058 | 81.620 | **42.778** | 366.5 | **8.72×** |

---

## Application Workloads (`median us/op`)

- `tui_list_scroll_64`: 64 coalesced `Viewport.move` events + sparse TUI render (header, mixed ANSI/RGB styles, `fillToEndOfLine` selection, footer).
- `tui_list_resize`: alternating terminal width (`cols` ↔ `cols - 8`) + full sparse TUI repaint.
- `wrapped_list_scroll`: `VariableViewport.moveRows` + `visibleItems` render over 500 pre-wrapped mixed ASCII/CJK/emoji items.
- `wrapped_list_resize`: alternating width + re-wrapping all 500 items (`.word`) + `RowIndex.build` + `VariableViewport.normalize` + full repaint.

| Case | Size | `v0.3.0` | `v0.3.1` | `v0.3.2` | `v0.4.0` | `main` (`6b0f201`) | `v0.3.0 → main` |
|---|---|---:|---:|---:|---:|---:|---:|
| `tui_list_scroll_64` | 24 × 80 | 37.003 | 37.241 | 28.453 | 22.636 | **18.063** | **2.05×** |
| `tui_list_resize` | 24 × 80 | 37.031 | 37.086 | 28.576 | 22.982 | **18.424** | **2.01×** |
| `wrapped_list_scroll` | 24 × 80 | 35.729 | 36.071 | 26.909 | 21.521 | **16.530** | **2.16×** |
| `wrapped_list_resize` | 24 × 80 | 2438.867 | 2381.502 | 1053.569 | 912.833 | **135.373** | **18.02×** |
| `tui_list_scroll_64` | 60 × 200 | 113.925 | 114.825 | 92.515 | 81.306 | **47.285** | **2.41×** |
| `tui_list_resize` | 60 × 200 | 106.067 | 106.967 | 85.285 | 71.755 | **49.155** | **2.16×** |
| `wrapped_list_scroll` | 60 × 200 | 167.786 | 167.592 | 123.208 | 100.814 | **66.162** | **2.54×** |
| `wrapped_list_resize` | 60 × 200 | 2548.260 | 2523.250 | 1127.625 | 964.704 | **143.413** | **17.77×** |

### Emitted Bytes per Application Op

| Case | Size | `v0.3.0`–`v0.4.0` | `main` (`6b0f201`) | Delta |
|---|---|---:|---:|---:|
| `tui_list_scroll_64` | 24 × 80 | 1943.2 | **1815.5** | -6.6% |
| `tui_list_resize` | 24 × 80 | 2632.5 | **2185.5** | -17.0% |
| `wrapped_list_scroll` | 24 × 80 | 1376.1 | **1317.5** | -4.3% |
| `wrapped_list_resize` | 24 × 80 | 1861.5 | **1772.0** | -4.8% |
| `tui_list_scroll_64` | 60 × 200 | 4794.1 | **4498.9** | -6.2% |
| `tui_list_resize` | 60 × 200 | 6890.0 | **5749.0** | -16.6% |
| `wrapped_list_scroll` | 60 × 200 | 1373.0 | **1350.5** | -1.6% |
| `wrapped_list_resize` | 60 × 200 | 9492.0 | **9328.0** | -1.7% |

---

## Reproducing

```sh
make benchmark
# or:
zig build benchmark -Doptimize=ReleaseFast
```
