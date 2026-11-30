#!/usr/bin/env python3
"""Write config.json for LibreLane (sky130A), with the SRAM macros' files taken from the installed PDK.

    python3 make_config.py            (uses $PDK_ROOT, e.g. /foss/pdks in IIC-OSIC-TOOLS)

It looks up each macro's .gds, .lef, .lib (TT corner) and SPICE netlist under
$PDK_ROOT/sky130A/libs.ref/sky130_sram_macros/ and stops with a clear message if one is missing.
Floorplan: a 2.8 x 2.64 mm die; feature buffer A (3 macros) and half of the weight buffer on the left, buffer B and
the other half on the right, the vector unit's four 1 KB local-memory macros along the top.
"""
import glob
import gzip
import json
import os
import sys

PDK = os.path.join(os.environ.get("PDK_ROOT", "/foss/pdks"), "sky130A")
LIB = os.path.join(PDK, "libs.ref", "sky130_sram_macros")


def find(macro, kind, patterns):
    for p in patterns:
        hits = sorted(glob.glob(os.path.join(LIB, "**", p.format(m=macro)), recursive=True))
        if hits:
            return hits[0]
    sys.exit(f"could not find the {kind} of {macro} under {LIB} (looked for {', '.join(p.format(m=macro) for p in patterns)})\n"
             f"run:  find \"$PDK_ROOT\" -name '{macro}*'   and tell me what it prints")


def timing_lib(macro):
    """The TT-corner .lib; if the PDK only ships it gzipped (.lib.gz), unpack a copy into macros/ next to this script."""
    p = find(macro, "timing library", ["{m}_TT_1p8V_25C.lib", "{m}_TT_1p8V_25C.lib.gz", "{m}*TT*.lib", "{m}*TT*.lib.gz",
                                        "{m}*.lib", "{m}*.lib.gz"])
    if not p.endswith(".gz"):
        return p
    out_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "macros")
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, os.path.basename(p)[:-3])
    with gzip.open(p, "rb") as fi, open(out, "wb") as fo:
        fo.write(fi.read())
    return out


def macro_entry(name, instances):
    return {
        "gds": [find(name, "GDS", ["{m}.gds"])],
        "lef": [find(name, "LEF", ["{m}.lef"])],
        "vh": [f"dir::{name}_bb.v"],
        "spice": [find(name, "SPICE netlist", ["{m}.lvs.sp", "{m}.spice", "{m}.sp"])],
        "lib": {"*": [timing_lib(name)]},
        "instances": instances,
    }


SRAM2 = "sky130_sram_2kbyte_1rw1r_32x512_8"      # 683.1 x 416.54 um
SRAM1 = "sky130_sram_1kbyte_1rw1r_32x256_8"      # 479.78 x 397.5 um

macros = {
    SRAM2: macro_entry(SRAM2, {
        "u_feat.BANK[0].u_mem":  {"location": [80, 80],     "orientation": "FN"},
        "u_feat.BANK[1].u_mem":  {"location": [80, 560],    "orientation": "FN"},
        "u_feat.BANK[2].u_mem":  {"location": [80, 1040],   "orientation": "FN"},
        "u_wgt.BANK[0].u_mem":   {"location": [80, 1520],   "orientation": "FN"},
        "u_featb.BANK[0].u_mem": {"location": [2035, 80],   "orientation": "N"},
        "u_featb.BANK[1].u_mem": {"location": [2035, 560],  "orientation": "N"},
        "u_featb.BANK[2].u_mem": {"location": [2035, 1040], "orientation": "N"},
        "u_wgt.BANK[1].u_mem":   {"location": [2035, 1520], "orientation": "N"},
    }),
    SRAM1: macro_entry(SRAM1, {
        "u_vu.LM[0].u_mac": {"location": [80, 2100],   "orientation": "S"},
        "u_vu.LM[1].u_mac": {"location": [800, 2100],  "orientation": "S"},
        "u_vu.LM[2].u_mac": {"location": [1519, 2100], "orientation": "S"},
        "u_vu.LM[3].u_mac": {"location": [2238, 2100], "orientation": "S"},
    }),
}

config = {
    "DESIGN_NAME": "accel_top",
    "VERILOG_FILES": ["dir::../rtl/*.v"],
    "VERILOG_DEFINES": ["USE_SRAM_MACRO", "SYNTHESIS"],
    "SYNTH_STRATEGY": "AREA 3",
    "SYNTH_HIERARCHY_MODE": "deferred_flatten",
    "VERILOG_POWER_DEFINE": "USE_POWER_PINS",
    "VDD_NETS": ["vccd1"],
    "GND_NETS": ["vssd1"],
    "CLOCK_PORT": "clk",
    "CLOCK_PERIOD": float(os.environ.get("CLOCK_PERIOD", "10.0")),
    "FP_SIZING": "absolute",
    "DIE_AREA": [0, 0, 2800, 2640],
    "FP_MACRO_HORIZONTAL_HALO": 15,
    "FP_MACRO_VERTICAL_HALO": 15,
    "PL_TARGET_DENSITY_PCT": 55,
    "PDN_CORE_RING": True,
    # Magic DRC on the full GDS reads every transistor inside the 12 SRAMs and needs more memory than a laptop has;
    # on the DEF view the SRAMs are checked as their LEF outlines (their insides come ready-made from the PDK).
    "MAGIC_DRC_USE_GDS": False,
    # Hold violations make a chip fail at any clock speed, setup violations only lower its speed. By default the
    # resizer refuses to fix hold if that would worsen setup; with setup far off (run1) that left hold broken.
    "PL_RESIZER_ALLOW_SETUP_VIOS": True,
    "GRT_RESIZER_ALLOW_SETUP_VIOS": True,
    # one more timing repair after global routing, with the real routes' wire lengths
    "RUN_POST_GRT_RESIZER_TIMING": True,
    "PDN_MACRO_CONNECTIONS": [".*u_mem vccd1 vssd1 vccd1 vssd1", ".*u_mac vccd1 vssd1 vccd1 vssd1"],
    "MACROS": macros,
}

with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "config.json"), "w") as f:
    json.dump(config, f, indent=2)
print("wrote config.json; macro files:")
for name, m in macros.items():
    for k in ("gds", "lef", "spice"):
        print(f"   {name} {k}: {m[k][0]}")
    print(f"   {name} lib: {m['lib']['*'][0]}")
