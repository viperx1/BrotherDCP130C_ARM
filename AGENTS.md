# AGENTS.md — BrotherDCP130C_ARM agent rules

## Proof standard: real prints only

- All print-pipeline optimizations MUST be proven by real prints on the
  Pi (`chris@192.168.0.54`, queue `Brother_DCP_130C`, `usb://Brother/DCP-130C`).
- Offline timings (`measure_speed.sh`, `time` on individual filters, byte
  counts) are supporting evidence only — they do NOT close an optimization.
- Minimum real-print proof per optimization:
  1. At least one live job exercising the changed code path completes with
     `lpstat -W completed` + `page_log` entry, zero filter/backend errors in
     `error_log`, and `brlpdwrapper` `START/END exit=0` in
     `/var/log/brother_dcp130c_prints.log`.
  2. Wall-clock `START→END` compared against the pre-fix baseline for the
     same payload (same file, same `-o` options) — report both numbers.
  3. Visual eyeball of the page where output could change (resolution,
     renderer, color mapping): confirm no regression vs baseline.
  4. `./verify_queue.sh --yes` still PASS (sequential IDs, both visible).
- Paper/ink discipline: prefer tiny text jobs for timing proofs; use the
  standard `color_test.pdf` (3 rects + gray ramp) only when color/rendering
  correctness is at stake. Never run bulk print loops.
- Record every proof in `PLAN_SPEED_OPTIMIZATION.md` §5 with job IDs,
  `START/END` timestamps, and `error_log` verdict. No merge without it.

## Merge gate: production verification first

- No code branch merges to `main` until its work is verified in production
  on the Pi (live queue `Brother_DCP_130C`, real print(s) per the proof
  standard above, `cupsd -t` clean, queue idle/enabled afterwards).
- Docs-only branches (`AGENTS.md`, `PLAN_*.md`, `README.md`, `INSTALL_*.md`
  prose) may merge without a print, but must still keep the full `bats`
  sweep green.
- Each fix ships individually: separate branch, `--no-ff` merge, push
  branch + `main`. Never bundle unrelated fixes to skip the gate.
