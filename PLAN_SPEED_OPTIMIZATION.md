# PLAN: Print speed optimization (DCP-130C on Pi 2B)

Date: 2026-12-08. Goal: cut wall-clock per print with zero output regression.

## 1. Measured pipeline (offline, Pi live, same `color_test.pdf` 3152B + `job1.txt` 84B)

```
stage                          time      bytes out   notes
texttopdf (txt only)           0.05s     1.4KB
pdftopdf                       0.07s     1.5–3.4KB
pdftops gs (color)             1.85–1.89s 167–170KB PS
pdftops poppler (color)        0.26s     15KB PS  (7x faster, NO gray PS)
brcupsconfpt1 (qemu i386)      10.9–11.0s RCFILE only (FIXED cost every job!)
psconvertij2 (2nd gs, 600dpi)  2.4–3.0s  89MB PPM (4860x6360 ppmraw, full page always)
brdcp130cfilter (qemu i386)    color600 25.4s → 1.9MB raster
                               color300 17.7s → 518–907KB (see §2)
                               color150 7.0s  → 136–227KB
                               mono600 14.8s  → 734KB
                               txt600  15.0s  → 49KB (white still scanned!)
usb backend (12Mbit FS)        ~0.05s txt / ~2s color600 (1MB/s eff.)
printer mechanics              ~5–10s (BiDir ON)
TOTAL live (filter START→END)  txt 28s / color600 40–52s  (matches offline sum)
```

90% of time = two qemu i386 binaries. 89MB PPM intermediate always full-page.

## 2. Resolution mapping (proven 2026-12-08)

`ensure_valid_resolution()` renamed PPD choices to numeric dpi to silence
CUPS `Bad resolution`, but `brcupsconfpt1` only understands the stock
`RResolution` names. Result: RCFILE stuck at `Resolution=600/RResolution=Normal`
even with `-o Resolution=300dpi` (proven: job 79 passed `Resolution=300dpi`,
RCFILE stayed 600). Resolution selection is currently DEAD.

Correct pairs (brute-forced live, no-ERROR = valid):
- 150dpi ↔ Draft (227KB, 7s, no ERROR)
- 300dpi ↔ Fast (907KB, 17.7s, no ERROR)
- 600dpi ↔ Normal (1.9MB, 25.4s, no ERROR)
- 600x600/Fine, 600x1200/Photo, 1200/Highest: hang (>30s) with 600 PPM —
  expect different PPM geometry `psconvertij2` never generates. Treat as
  unsupported; hide or map to Normal until proven.

Wrong pairs emit `ERROR: Reading pixels failed` but still produce output
(truncated/dithered — do NOT ship mismatched pairs).

## 3. Opportunities (ordered by win / risk)

1. **Cache/skip `brcupsconfpt1` (11s, zero-risk).** Same options → same RCFILE.
   Hash `CUPSOPTION` + PPD mtime; skip qemu call on hit. Saves 11s every
   repeated job (the common phone-reprint case).
2. **Native `brcupsconfpt1` replacement (<0.1s, low-risk).** Tiny INI writer:
   parse `media/PageSize/Resolution/BRMonoColor/ColorModel/print-color-mode`
   + passthrough, write `brdcp130crc`. Eliminates qemu for ALL jobs.
3. **Conditional renderer (1.6s color, low-risk).** `poppler` 0.26s vs `gs`
   1.89s, but poppler can't do gray PS. Queue default stays `gs` for safety;
   per-job: mono→gs, color→poppler. Needs `pdftops-renderer` override hook.
4. **Restore resolution control + 300dpi Fast default for text (8s + 73% USB,
   medium-risk).** Map numeric→RResolution in wrapper, expose Draft/Fast/
   Normal only. 300dpi halves each dimension (23MB PPM, 518–907KB raster).
   Validate with real prints: text at 300dpi must be visually identical.
5. **Native `brdcp130cfilter` rewrite (15–25s, high-risk/high-reward).**
   PPM→Brother ESC/P RLE. Requires format RE + bit-exact validation vs qemu
   output at all 3 resolutions × mono/color. Biggest win, do last.
6. **USB (hardware cap).** `lsusb -t` shows `12M` Full-Speed (dwc_otg).
   1.9MB→~2s. Only smaller rasters help; no software fix for 12M PHY.
   `BiDir ON` already set; keep.

## 4. Instrumentation

- `measure_speed.sh` (new): offline per-stage `date +%s.%N` timing + byte
  counts, no paper, no CUPS restart. Matrix: `{txt,colorPDF} × {gs,poppler}
  × {150,300,600}` where valid.
- `brcups_native.py` + `parity_matrix.sh`: native/byte-parity harness.
- Live: existing `/var/log/brother_dcp130c_prints.log` START/END +
  `page_log` + `lpstat -W completed` (already proven for jobs 77/78).
- Data transfers: every stage output `stat -c%s` logged; USB bytes =
  final raster size (`od` header confirms ESC/P).

## 5. Acceptance

- Same input → byte-comparable output (except timestamps) at 600/Normal
  before/after each fix; real print eyeball for 300/Fast + mono.
- `./verify_queue.sh --yes` still PASS (sequential IDs, both visible).
- Full `bats` sweep green.

## 6. Production proof 2026-12-08 (jobs 80–85, tiny text, same payload class)

All live on Pi `main@5cb1356` + uncommitted speed patches (v2 cache +
mapping + PPD trim to 150/300/600, `cupsd -t` OK, queue idle/enabled).
Zero `error|fail|not available|Reading pixels` for every job below;
each has `page_log` entry + `brlpdwrapper START/END exit=0`.

| Job | Options | START→END | Result |
|-----|---------|-----------|--------|
| 80 | default 600 (cache path unwritable `/var/cache`, miss) | 00:36:20→00:36:46 = 26s | baseline miss; exposed lp permission bug |
| 81 | default 600 (cache primed, path fixed) | 00:38:08→00:38:35 = 27s | miss, wrote `/var/cache/cups/…` (lp:lp) |
| 82 | same effective opts, new job-uuid/title (hit) | 00:38:56→00:39:11 = 15s | **HIT saves 12s**; normalization proven (volatile-only diff) |
| 83 | `-o Resolution=300dpi` | 00:39:26→00:39:47 = 21s | RCFILE `300/Fast`, no Reading-pixels; mapping proven both ways (back to 600/Normal on job 84) |
| 84 | verify_queue job1 (default) | 00:40:38→00:41:07 = 29s | miss (key order-fix changed canonical form) |
| 85 | verify_queue job2 (default) | 00:41:07→00:41:24 = 17s | hit, clean key `finishings=3 … Copies=1` (no `date-` fragments); zero errors |

`./verify_queue.sh --yes` PASS: sequential 84→85, both visible
simultaneously; WARN `no Print-Job` is the known Create-Job artifact.
PPD live trimmed 6→3 choices (`lpoptions` shows `150dpi 300dpi *600dpi`).
USER EYEBALL CONFIRMED 2026-12-08 (reprints jobs 93/94/95, shifted 5 lines
down for the top-edge crop): all readable, 300dpi text clean vs 600dpi —
mapping cleared for merge.

## 7. Native brcups replacement (proven 2026-12-08, jobs 86–89)

strace showed `brcupsconfpt1` is a fork-per-option wrapper: it runs
`/usr/bin/brprintconf_dcp130c` (another i386 ELF) 17×/job
(`-pt/-corm/-sd/-bidir/-mirro/-ce/-cm/-doc/-ht/-md/-thick/-copy/-brit/
-cont/-red/-green/-blue/-reso` implied), each ~0.6s under qemu = ~11s.
`brcups_native.py` applies identical RCFILE updates in-process (<0.1s);
the miss branch tries native first, falls back to the binary on exit 3.
Parity matrix (`parity_matrix.sh`, RCFILE dict-compare, 7 cases): 5/7
identical; the 2 diffs are binary bugs the native fixes — ignored
`Resolution=` (dead selection, §2) and ignored `Copies=` (multi-copy jobs
printed 1 page; native writes `Copies=2` correctly).

Production proof (live, zero `error|fail|not available|Reading pixels`
for jobs 86–89, all `exit=0` + `page_log`):
- Job 86 (`-o Resolution=600dpi`, forced miss): 01:01:02→01:01:18 = **16s**
  vs 27s old miss (native saves ~11s on the miss path).
- Job 87 (`lp -n 2`): RCFILE `Copies=2`, completed 50s. USER EYEBALL
  CONFIRMED 2026-12-08 (reprint jobs 93–95 readable, proof_f 2-sheet
  behavior as designed).
- Jobs 88/89 (`verify_queue.sh --yes`): PASS (sequential, both visible),
  18s/17s hits.

## 8. brfilter RE status (deferred — biggest lever, highest risk)

## 9. Native RCFILE permission fix (job 86+ evidence)

The native writer's tmp+rename left the RCFILE `lp:lp 600` (filter user +
umask): monitoring reads broke and the offline chain failed on the
unreadable RC. Fixed: `os.chmod(rc, 0o644)` after replace (lp stays owner,
world-readable, lp-writable — matching binary-era accessibility).
Regression test asserts mode 644. Live proof: next miss-write leaves
`-rw-r--r-- lp lp` (verified on the following miss job before merge).

Known-plaintext probes (offline, piped PPM → binary, no paper):
- all-white Letter/600/Color: 9s → 3,626B. Framing: 3,328 NUL preamble +
  55B job header (`ESC | ... ESC @ ... R...I1...`) + body + `FF ESC @`.
  White body = 12 × [`I1` + 6×`46 88 0e`] (72 white-triples for 6,360 lines).
- Single black row 0: +1,232B. Encoding is PackBits-like (`5A` = 91-literal
  runs; `FF xx` repeat codes; `84/88/8C...` repeat headers), per-plane.
- all-black: 79s → 446KB. all-red: 87s → **16MB** (diffusion halftone
  explodes saturated solids — Photo/Natural composite path).
- Output is DETERMINISTIC (byte-identical reruns) → any future parallel or
  native encoder is validatable offline via `cmp`.
- Hypothesis (unproven): solid black encodes all planes (= composite black
  in Photo mode) — a K-only text path (Graphics mode) may be much faster.
- Mode-switching matrix (offline, realistic 20-line text + color PPM):
  realtext base 17s/259KB vs Graphics 6s/188KB; color base 12s/785KB vs
  Graphics 5s/64KB; Dither byte-identical to base (no effect). BUT pure
  single-black-row synthetic input SEGFAULTS brfilter under Graphics/Dither/
  None (qemu signal 11) while the same input is fine in Photo — a real
  single-line memo or solid-black vector could crash the filter and fail
  the print. DECISION: mode-switching ABANDONED (reliability first: Photo
  path has zero errors across 30+ live jobs; 64KB-vs-785KB color output
  would also need extensive photo proof).
- Decision: native full-raster encoder deferred (must replicate Brother
  color science + halftone + framing; weeks, print-defect risk). Next
  cheapest wins first: 300dpi default consideration (readability now
  confirmed; decision + proof pending), conditional poppler for color
  (~1.6s, small).
