# Physical design log (sky130, LibreLane 3.0.17)

What we ran, what failed, why, and what we do about it. Newest results first.

## How to run

```
cd physical_design
./run_pd.sh <tag> [clock period ns, default 10] [step to resume from]
```

- `make_config.py` writes `config.json` with the SRAM macros' files taken from the installed PDK.
  A gzipped `.lib` is unpacked into `macros/`.
- A memory watchdog stops LibreLane before the machine runs out of memory: `WATCHDOG_MB`, default 1500; 0 turns it off.
- Detailed routing uses `DRT_THREADS` threads (default 2).
- A stopped run can be resumed from any step, keeping everything before it:
  `WATCHDOG_MB=500 ./run_pd.sh run1 10 OpenROAD.DetailedRouting`.
- The reports worth keeping from a run (timing, LVS, DRC, antenna, IR drop, metrics, layout picture) go to `reports/<tag>/` with `./collect_reports.sh <tag>`; run1's are in `reports/run1/`.
- Per-block timing without place and route (minutes): `block_sta/run_block_sta.sh [period]`.
- How busy the array and the vector unit are, per layer: `cd simulation && PROFILE=1 ./run_model.sh`.

## run1: 10 ns target, die 2.8 x 2.64 mm, 12 SRAM macros

The flow ran all 80 steps. The layout is in `runs/run1/final/gds/accel_top.gds`.
About 490,000 placed cells: roughly 115,000 logic cells, the rest tap, decap and fill cells.

| Check | Result |
|---|---|
| LVS (Netgen) | **passed**: the layout matches the netlist |
| KLayout DRC | 0 errors. This deck mostly checks the metal layers, so it does not cover the n-well tap rule below. |
| Magic DRC | 3634 errors, all one rule: nwell.4 "nwells must contain metal-connected N+ taps" (see below) |
| Antenna | 2 nets / 2 pins |
| Setup | violated in every corner (see below) |
| Hold | violated in every corner, up to -0.41 ns (tt) / -1.25 ns (ss) |
| Max slew / max cap | violated, mostly at the slow corner (25,926 slew, 976 cap) |

Post-route timing (`58-openroad-stapostpnr/summary.rpt`):

| Corner | Setup WNS | Longest path | Max clock | Hold WNS |
|---|---|---|---|---|
| nom tt 25C 1.80V | -11.44 ns | 21.4 ns | ~47 MHz | -0.41 ns |
| nom ss 100C 1.60V | -30.82 ns | 40.8 ns | ~25 MHz | -0.99 ns |
| nom ff -40C 1.95V | -3.69 ns | 13.7 ns | ~73 MHz | -0.41 ns |

### What failed, why, and the fix

**1. Setup: the vector unit is the slow path.**
The worst path is entirely inside the vector unit, all in one cycle:

> program counter → program memory (flip-flops) → decode → register-file read → operand muxes → 32x16 multiplier

`block_sta` predicted 20.6 ns for it before routing; the routed chip measures 21.4 ns (tt).

Fixes, in the RTL:
- **Pipelining:** a register after the instruction fetch, and the multiplier split over two cycles.
- **Divided clock:** the vector unit runs on a clock divided by 2, in step with the main one.
  The profiler shows the vector unit busy only 1-9% of each conv layer (28% in layer 0, 40% in the softmax),
  and the array never waited for it, so half speed costs well under 1%.

Other blocks, logic only (`block_sta`, tt, before wires):

| Block | Path | Logic-only fmax | Cause |
|---|---|---|---|
| Vector unit | 20.6 ns | 49 MHz | as above |
| DMA | 10.6 ns | 95 MHz | chained counter compares |
| Writeback | 9.5 ns | 105 MHz | 24-bit address adder |
| Systolic array | 8.5 ns | 117 MHz | 8x8 multiply and 32-bit add in one cycle per PE |
| Layer config | 8.2 ns | 122 MHz | size calculations |

To go well above 100 MHz:
- the PE needs a register between the multiply and the add;
- the DMA, writeback and config paths need shorter compares and adds.

**2. Hold: the repair was blocked by the setup violations.**
By default the resizer will not fix a hold violation if doing so makes setup worse. With setup 11-30 ns off almost everywhere, almost nothing got fixed. Hold violations make a chip fail at any clock speed, so they come first.

Fix (in `make_config.py` from now on):
- `PL_RESIZER_ALLOW_SETUP_VIOS` and `GRT_RESIZER_ALLOW_SETUP_VIOS` are true.
- `RUN_POST_GRT_RESIZER_TIMING` is true: one more repair pass after global routing.

**3. Magic DRC nwell.4 (3634): very likely a by-product of the DEF-view check, being confirmed.**
- Magic on the full GDS ran out of memory, because it reads every transistor of the 12 SRAMs.
  So `MAGIC_DRC_USE_GDS` is false: Magic checks the DEF view, with cells as their abstracts.
- The errors are spread over the whole die (y from 12 to 2626 um, every x range). Every n-well segment of every pair of standard-cell rows is flagged, not one region. Tap cells were inserted (step 19, TapEndcapInsertion).
- So this is most likely the abstract views not showing the taps' contacts.
- A first check of the DEF for tap cells found 0, but that script's pattern missed LibreLane's `+ SOURCE DIST` field, so it proves nothing yet.

To confirm:
1. `grep -c tapvpwrvgnd runs/run1/final/def/accel_top.def` should be in the thousands.
2. Run Magic DRC on the GDS of a small window of the chip.

If the taps really are missing somewhere, fix it in the floorplan or the tap distance.

**4. Antenna, 2 nets.** Fix: more antenna-repair iterations, or diode insertion on those nets, in run2.

**5. Max slew / max cap.** Mostly at the slow corner. These come with the setup problem: long nets driving many loads at a clock target the logic cannot reach. Expected to shrink a lot with a reachable target and the RTL changes. If not, lower the resizer's max wire length.

### Problems getting the flow to run (all fixed)

| Problem | Cause | Fix |
|---|---|---|
| `make_config.py` could not find the SRAM `.lib` | the PDK ships it gzipped (`.lib.gz`) | unpack it into `macros/` |
| LibreLane looked for `sg13g2_stdcell` | IIC-OSIC-TOOLS was set to the IHP PDK (`PDK`, `STD_CELL_LIBRARY`) | `run_pd.sh` sets sky130 and passes `--scl sky130_fd_sc_hd`; for the GUI tools, `sak-pdk sky130A` |
| Stopped by the watchdog in detailed routing, twice | WSL gives Linux only half the RAM (8 of 16 GB) and no swap | `C:\Users\<you>\.wslconfig` with `memory=13GB` and `swap=16GB`, then `wsl --shutdown` |
| Stopped by the watchdog in Magic DRC | Magic on the full GDS loads every SRAM transistor | `MAGIC_DRC_USE_GDS: false` |
| Each failure cost a whole day | the flow restarted from synthesis | `run_pd.sh` resumes from any step (`--from`) |

### Viewing the layout

- KLayout: `klayout runs/run1/final/gds/accel_top.gds`. Pick the sky130 technology, set Levels `0..0` to see cells as boxes, and press F2 to fit. The libEGL/MESA warnings only mean there is no GPU in WSL.
- OpenROAD:
  `librelane --manual-pdk --pdk sky130A --scl sky130_fd_sc_hd --last-run --flow OpenInOpenROAD config.json`.
  It has separate Macros / StdCells checkboxes and heat maps: placement density, routing congestion.
  Standard cells are drawn only once zoomed in.

## Next: run2

1. RTL:
   - vector unit: pipelining, and a clock divided by 2 in step with the main one;
   - PE: a register between the multiply and the add;
   - shorter DMA, writeback and config paths.
   All bit-exact tests and the formal proofs re-run.
2. Config: the hold settings above, antenna repair, and a clock target picked from the new `block_sta` numbers.
3. Confirm or fix the nwell.4 result.
