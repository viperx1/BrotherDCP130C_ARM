#!/usr/bin/env python3
"""Native replacement for Brother's i386 brcupsconfpt1 + brprintconf_dcp130c.

Proven need (Pi, 2026-12-08): brcupsconfpt1 forks /usr/bin/brprintconf_dcp130c
once per option (17 forks/job: -pt/-corm/-sd/-bidir/...), each ~0.6s under
qemu-user-static = ~11s fixed cost per cache-miss job. This script applies the
same RCFILE updates in-process (<0.1s) with identical key/value semantics.

Usage (same argv as brcupsconfpt1, only CUPSOPTION matters):
    brcups_native.py DCP130C <ppd> <level> "<CUPSOPTION>" <name>

Exit codes: 0 = RCFILE updated (caller skips the binary);
            3 = unknown/unsafe input (caller falls back to the i386 binary).

Behavior contract (validated against the binary across an option matrix):
- Missing option -> keep existing RCFILE value (binary is stateful too),
  EXCEPT Resolution which falls back to 600/Normal (PPD *DefaultResolution*,
  matching the .real resolution-mapping fixup).
- Unknown CUPS keys (finishings, job-uuid, pdftops-renderer, ...) ignored.
- Unknown VALUE for a known key -> exit 3 (binary fallback), never guess.
- RCFILE keys not in the map (e.g. Language) preserved byte-identical.
- Atomic write (tmp + os.replace). No stdout output (CUPS filter context).
"""
import os
import re
import sys

RC_PATH = "/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc"
FUNC_PATH = "/usr/local/Brother/Printer/dcp130c/inf/brdcp130cfunc"

# CUPSOPTION key -> (RCFILE key, value translator).
# Translator takes the raw CUPS value, returns the RCFILE value or None
# (None = invalid -> exit 3 fallback).
def _ident(v):
    return v


def _corm(v):
    if v == "BrMono":
        return "Mono"
    if v == "BrColor":
        return "Color"
    return None


def _reso(v):
    # Numeric DPI (our PPD) -> driver Resolution + RResolution.
    # Authoritative pairs from `brprintconf_dcp130c -reso` (Pi, 2026-12-08):
    #   Draft->150, Fast->300, Normal->600.
    table = {"150dpi": ("150", "Draft"),
             "300dpi": ("300", "Fast"),
             "600dpi": ("600", "Normal")}
    return table.get(v)


def _onoff(v):
    return v if v in ("ON", "OFF") else None


def _num(v):
    return v if re.fullmatch(r"-?\d+", v) else None


# (rc_key, translator, is_resolution)
MAP = {
    "PageSize": ("PaperType", _ident, False),
    "media": ("PaperType", _ident, False),
    "BRMonoColor": ("ColorOrMono", _corm, False),
    "ColorModel": ("ColorOrMono",
                   lambda v: "Mono" if v == "Gray" else ("Color" if v == "RGB" else None), False),
    "BRSlowDrying": ("SlowDrying", _onoff, False),
    "BRColorMediaType": ("Media", _ident, False),
    "BRColorPaperThick": ("PaperThick", _ident, False),
    "BRBiDir": ("BiDirPrint", _onoff, False),
    "MirrorPrint": ("MirrorPrint", _onoff, False),
    "Mirror": ("MirrorPrint", _onoff, False),
    "BRDocument": ("Document", _ident, False),
    "BRColorMatching": ("ColorMatch", _ident, False),
    "BRHalfTonePattern": ("HalfTone", _ident, False),
    "BRColorEnhancement": ("ColorEnhance", _onoff, False),
    "BRBrightness": ("Brightness", _num, False),
    "Brightness": ("Brightness", _num, False),
    "BRContrast": ("Contrast", _num, False),
    "Contrast": ("Contrast", _num, False),
    "BRRed": ("RedKey", _num, False),
    "BRGreen": ("GreenKey", _num, False),
    "BRBlue": ("BlueKey", _num, False),
    "Copies": ("Copies", _num, False),
    "Collate": ("Collate", _onoff, False),
    "Resolution": (None, _reso, True),  # special: sets two RCFILE keys
}


def load_allowed_sets(func_path):
    """Parse brdcp130cfunc SelectionItem values: {RCFILE key: {values}}."""
    allowed = {}
    try:
        with open(func_path) as fh:
            text = fh.read()
    except OSError:
        return allowed
    for m in re.finditer(r"(\w+)=\{([^}]*)\}", text):
        key, vals = m.group(1), m.group(2)
        allowed[key] = {v.strip() for v in vals.split(",") if v.strip()}
    return allowed


def parse_rc(rc_path):
    header, pairs, order = None, {}, []
    try:
        with open(rc_path) as fh:
            for line in fh.read().splitlines():
                line = line.rstrip("\r\n")
                if not line:
                    continue
                if line.startswith("["):
                    header = line
                    continue
                if "=" in line:
                    k, v = line.split("=", 1)
                    if k not in pairs:
                        order.append(k)
                    pairs[k] = v
    except OSError:
        return None, {}, []
    return header or "[DCP130C]", pairs, order


def main(argv):
    if len(argv) < 6:
        return 3
    cups_option = argv[4]
    tokens = cups_option.split()
    updates = {}  # RCFILE key -> value (Resolution handled as tuple)
    for tok in tokens:
        if "=" not in tok:
            continue
        key, val = tok.split("=", 1)
        if key not in MAP:
            continue  # unknown CUPS keys ignored (finishings, job-uuid, ...)
        rc_key, trans, is_reso = MAP[key]
        if is_reso:
            got = trans(val)
            if got is None:
                # Unsupported mode (e.g. 600x600dpi/Fine hangs the backend):
                # fall back to the binary so behavior stays identical.
                # (The .real resolution fixup clamps these to 600/Normal
                # afterwards; native parity = do not invent values here.)
                return 3
            updates["Resolution"], updates["RResolution"] = got
            continue
        got = trans(val)
        if got is None:
            return 3
        # BRMonoColor and ColorModel both map to ColorOrMono; explicit
        # BRMonoColor wins (it is appended by the grayscale patch).
        if rc_key == "ColorOrMono" and key == "ColorModel" and "ColorOrMono" in updates:
            continue
        updates[rc_key] = got

    rc_path = os.environ.get("BRCUPS_RC", RC_PATH)
    func_path = os.environ.get("BRCUPS_FUNC", FUNC_PATH)
    header, pairs, order = parse_rc(rc_path)
    if not pairs and not order:
        return 3  # missing/unreadable RCFILE -> binary fallback
    allowed = load_allowed_sets(func_path)
    # Validate enumerated values against brdcp130cfunc (like the binary).
    for k, v in updates.items():
        if k in ("Brightness", "Contrast", "RedKey", "GreenKey", "BlueKey", "Copies",
                 "Resolution", "RResolution"):
            continue  # numeric / driver-mapped, already validated
        if k in allowed and v not in allowed[k]:
            return 3
    # Default Resolution (PPD *DefaultResolution: 600dpi) when absent,
    # matching the .real resolution-mapping fixup.
    if "Resolution" not in updates:
        updates["Resolution"], updates["RResolution"] = "600", "Normal"
    for k, v in updates.items():
        if k not in pairs:
            order.append(k)
        pairs[k] = v
    tmp = rc_path + ".native-tmp"
    with open(tmp, "w") as out:
        out.write(header + "\n")
        for k in order:
            out.write("%s=%s\n" % (k, pairs[k]))
    # lp filter user owns the new inode after replace (tmp+rename); force
    # 644 so monitoring (chris) and future runs keep working. Proven need:
    # without this the RCFILE went lp:lp 600 and broke offline reads.
    os.replace(tmp, rc_path)
    try:
        os.chmod(rc_path, 0o644)
    except OSError:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
