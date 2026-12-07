# PLAN: Color conversion (Grayscale / BRMonoColor + Poppler vs Ghostscript)

Branch: `feature/stable-printer-uuid` (base `5cbdcb4`)
Date proven: 2026-12-07 CET (Jobs 58/59 from SM-A528B)

## 1. Proven problem

Both tonight's jobs rendered but logged:

`[Job 58] Grayscale/monochrome printing requested ... but Poppler is not able to convert to grayscale/monochrome PostScript.`
`Use "pdftops-renderer" option (see cups-filters README) to use Ghostscript or MuPDF ...`
(same for Job 59, `error_log` 18:33:57 + 18:34:31)

Current repo state already handles *option translation* but not *rendering*:
- `install_printer.sh:831-861` injects BRMonoColor patch: `ColorModel=Gray|print-color-mode=monochrome -> BRMonoColor=BrMono`. Covered by `tests/test_grayscale_patch.bats`. Good.
- Comment at `:831-835` notes old Ghostscript `ps2write` wrapper caused `No pages found!` so it was removed. Correct call at the time.
- Remaining gap: chain is `pdftopdf -> pdftops (Poppler default) -> brlpdwrapperdcp130c -> usb`. Poppler `pdftops` cannot do gray PostScript, so B&W jobs either print in color or dither wrong, even though `BRMonoColor=BrMono` arrives correctly.

PPD already advertises both paths (`ColorModel RGB/Gray` + `BRMonoColor BrColor/BrMono` + `APPrinterPreset` + `print-color-mode-supported=color,monochrome`), so clients *can* request mono — the filter just cannot honor it end-to-end.

## 2. Goal

- `print-color-mode=monochrome` from Android/iOS produces true B&W on DCP-130C, no Poppler warning, no `No pages found!` regression.
- Color path unchanged (`print-color-mode=color` -> `BRMonoColor=BrColor`, `ColorModel=RGB`).

## 3. Options

**A. Per-queue `pdftops-renderer` default (Recommended).**
- cups-filters supports `pdftops-renderer={poppler,gs,mupdf}` as job option and as PPD default (`pdftops-renderer-default`). Set default to `gs` (Ghostscript, already a dependency in `install_dependencies()`) or `mupdf` if installed, only for this queue.
- Pros: one-line change, no wrapper, upstream-supported. Cons: gs slower on Pi 2B (~extra 10-30s, acceptable; Job 59 already took 125s).

**B. Conditional prefilter (Fallback, only if A fails).**
- Reintroduce a *conditional* `cupsFilter2` that runs only when `ColorModel=Gray`, using `gs -sDEVICE=ps2write -dProcessColorModel=/DeviceGray`. Previous failure was unconditional wrapping; conditional avoids breaking color.
- Pros: full control. Cons: more code, PPD/filter maintenance, needs `No pages found!` regression test.

**C. Do nothing (NOT recommended).**
- Keeps warning, wastes color ink on B&W jobs. Documented here so we do not choose it by accident.

## 4. Implementation steps

1. `ensure_color_renderer()` in `install_printer.sh`, after `configure_printer()`:
   - Detect `gs` (`command -v gs`) else `mutool`, else leave Poppler + WARN.
   - Idempotent PPD append (guard marker `# --- Brother pdftops-renderer ---`):
     `*cupsFilter2: "application/pdf application/vnd.cups-postscript 100 pdftops"`.
     Prefer queue default via `lpadmin -p Brother_DCP_130C -o pdftops-renderer-default=gs` (verify key name on Pi CUPS 2.4.10 with `lpoptions -p ... -l`; fall back to PPD `*Defaultpdftops-renderer: gs` if the `lpadmin` key is rejected).
   - Keep existing BRMonoColor `sed` patch untouched; renderer fix is orthogonal (rendering vs option).
   - Restart CUPS once.
2. Verify: `grep -i pdftops-renderer /etc/cups/ppd/Brother_DCP_130C.ppd`, `cupsd -t`, then B&W + color test prints from A52s:
   - B&W must show **no** Poppler warning in `error_log`, `BRMonoColor=BrMono` in filter debug, paper output gray.
   - Color must still show `BrColor`, no regression.
3. Docs: `INSTALL_PRINTER.md` new subsection under Configure, `README.md` troubleshooting "Android: color settings ignored" extended with renderer note + `lpoptions` to switch per-job (`-o pdftops-renderer=gs`).
4. Tests: new `tests/test_color_renderer.bats`:
   - mock PPD, run `ensure_color_renderer`, assert single marker line on re-run, `bash -n` on touched filter still passes, `BRMonoColor` patch still present.
   - negative: no `gs`/`mutool` -> leaves PPD unchanged + WARN.
5. Manual acceptance: `./verify_queue.sh --yes` still passes (2x sequential IDs), plus one B&W PDF from phone completes with zero `Poppler` warnings.

## 5. Rollback

- Remove marker block from PPD, `lpadmin -p ... -R pdftops-renderer-default`, restart CUPS. BRMonoColor patch stays (independent).

## 6. Evidence to keep in PR

- `error_log` before/after snippets for same B&W file, `lpstat -W completed`, photo/scan of B&W output.

## 7. Confirmation 2026-12-07 CET (Jobs 73/74/75/76, Pi `main@3f2fded`)

Implemented as `ensure_color_renderer()` + `main()` hook (`lpadmin -p Brother_DCP_130C -o pdftops-renderer=gs`,
auto-detect gs->mupdf, `COLOR_RENDERER=` override, `poppler` aliased to `pdftops`). Same
`/tmp/color_test.pdf` held constant (3 rects `1 0 0 / 0 1 0 / 0 0 1` + 4 rects `0 / 0.25 / 0.5 / 0.75 gray`).

- Job 73 (B&W `print-color-mode=monochrome`, queue default gs): completed in 42s, zero Poppler warnings.
- Job 74 (same file, explicit `-o pdftops-renderer=poppler`): `Invalid value for "pdftops-renderer": "poppler"` +
  `Grayscale/monochrome ... Poppler is not able to convert` reproduced; valid set is `gs|pdftops|mupdf|hybrid`.
  Job then stalled on a real paper jam and was canceled (timing voided by jam, warning causality still valid).
- Job 75 (color `print-color-mode=color`, gs): completed 23:15:36 after jam cleared, zero warnings.
- Job 76 (same color file, plain `lp`, gs): completed in 55s, zero warnings, queue idle. Printer
  power-cycled to flush canceled-74 buffer; device re-enumerated `dev 4 -> dev 6`, CUPS tracked fine.
- Visual scan of Job 76 page (`scanimage -d brother2:bus1;dev1 --mode '24bit Color' --resolution 150`,
  `1232x1736`, blank paper `~251,254,251`): red `(247,113,134)`, green `(137,185,106)`,
  blue `(74,141,183)` all dominant-correct; ramp lum `109 -> 126 -> 165 -> 232` with spreads `8/5/15/6`
  (neutral, distinct steps). Verdict: PASS. Cosmetic only: faint speckled ghost right of blue/gray bars
  (not in PDF, ink mist / post-jam offset) + normal pass banding. Scans kept as `visual_check.pnm`,
  `bars_crop.png`, `ramp_crop.png`.
