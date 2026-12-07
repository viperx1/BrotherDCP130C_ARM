# PLAN: Other proven printer-side fixes (from 2026-12-07 logs)

All below were observed tonight on `BrotherDCP130C (192.168.0.54)`, all fixable in `install_printer.sh` + docs. Ordered by impact.

## 1. `PageLogFormat` empty -> no `page_log` (proven)

- `cupsd.conf` has bare `PageLogFormat` with no value; `/var/log/cups/page_log` missing (`tail: No such file`).
- `INSTALL` already sets `LogLevel info` + `PreserveJobHistory On` but never sets the format string, so per-page accounting is silently off.
- Fix: idempotent `ensure_page_log()` sets `PageLogFormat "%p %u %j %T %P %C %{job-billing} %{job-originating-host-name} %{job-name} %{media} %{sides}"` (CUPS default), restart once, `test -f /var/log/cups/page_log` after a test print.
- Test: `tests/test_page_log.bats` asserts single line, no dup on re-run.

## 2. `usblp` vs `airsaned` fighting over USB (proven, dmesg)

- `dmesg | grep usblp`: `usblp0: removed` / re-added ~20x, plus `usbfs: interface 0 claimed by usblp while airsaned sets config #1` + `process 1282 (airsaned) did not claim interface 1`.
- Printer needs `usblp` (`usb://Brother/DCP-130C`), scanner/airscan wants libusb. AirSane probing the printer interface causes flaps; during a flap a backend write can stall (Job 59 took 125s).
- Fix: udev rule pinning `04f9:01a8` printer interface to `usblp` and telling `airsaned` to ignore it (AirSane `ignore` list or systemd override), OR blacklist `usblp` + force CUPS `usb` backend via libusb if backend supports it. Pick one after `lsusb -v` + `airsaned.conf` check. Document choice here before coding.
- Test: `dmesg` shows zero `removed` across 2x `verify_queue.sh` runs.

## 3. `Bad resolution Draft/Fast/Normal/Fine/Photo/Highest` (proven, every reload)

- `error_log` on every CUPS reload lists 6x `Bad resolution ... for Brother_DCP_130C`. PPD `Resolution` keywords do not match CUPS 2.4 expected `HWResolution`/numeric DPI.
- Fix: patch installed PPD `*Resolution` block to valid DPI list for DCP-130C (e.g. `600dpi`), keep display names via `*OpenUI *Resolution`. `cupsd -t` + `grep -i resolution` clean.
- Test: extend `test_driver_modifications.bats` to assert zero `Bad resolution` after reload.
- CONFIRMED 2026-12-08: `ensure_valid_resolution()` rewrites choices to
  `150dpi/300dpi/600dpi/600x600dpi/600x1200dpi/1200dpi` (translations + empty
  snippets byte-identical, default `600dpi`). Live: full `systemctl restart
  cups` → `Bad resolution` count 72 → 72 (zero new lines), `cupsd -t` OK,
  queue undisturbed. Tests: `tests/test_ppd_resolution.bats` 8/8.

## 4. Job-history bloat: `MaxJobs 500` + `Limiting Get-Jobs to 500` (proven)

- `error_log` 18:26:51/58 + 18:38:03: `[Client N] Limiting Get-Jobs response to 500 jobs`. `lpstat -W completed` as non-owner hides others (JobPrivate), so history looks empty while CUPS carries 500.
- Fix: `MaxJobs 100` + `PreserveJobHistory 7d` (or `On` + weekly `cancel -a -x` cron documented), keep `PreserveJobFiles No`. Update `lib_persistent_log.sh` rotation comment.
- Test: `test_logging_and_config.bats` asserts new values, no dup lines.
- REJECTED 2026-12-08 by user - potential future issue only, nothing proven:
  live spool is 22 files / 92K, cupsd RSS 7.8 MB, 21 retained jobs vs the
  500 cap, i.e. no truncation, no pressure, no slowdown. The 13 `Limiting
  Get-Jobs` hits fire on uncapped requests (our own `lpstat -W completed`
  polling included - confirmed 00:06:54 during verification) and a lower
  MaxJobs would not silence them. `MaxJobs 500` stays (also asserted by
  `test_persistent_logging.bats`). Revisit only if retained history ever
  actually approaches 500.

## 5. `ErrorPolicy retry-job` can loop on hard backend failure (proven config, not yet triggered)

- `cupsd.conf` sets `ErrorPolicy retry-job`. If USB drops mid-job, CUPS retries forever instead of stopping the queue.
- Fix: keep `retry-job` for paper-out (desired) but document `cancel -a` + `cupsenable` recovery in README, and add `verify_queue.sh` note. Only change to `stop-printer` if we see a loop in the wild.
- CONFIRMED 2026-12-08: `retry-job` is INTENTIONAL - proven correct 2026-12-07
  when jammed Job 75 waited through the blockage and completed alone after
  the jam was cleared (canceling, as with Job 74, destroys the job). Zero
  `retry-job` loop incidents in `error_log` to date. Docs-only fix: README
  "Print job stuck in queue" now explains wait-vs-cancel + `cupsenable`,
  `verify_queue.sh` header carries the pointer. Tests:
  `tests/test_error_policy_docs.bats` 5/5 (incl. guard that the installer
  never switches to `stop-printer`).

## 6. Transient `brlpdwrapperdcp130c not available` on reinstall (proven Dec 4)

- `error_log.4.gz` Dec 4 04:04:29: `File /usr/lib/cups/filter/brlpdwrapperdcp130c not available` during queue delete+create window. Tonight's reinstall-in-place (stable-UUID) avoids it, but first-time install still has a window.
- Fix: already mostly fixed by in-place update; add post-install `test -x /usr/lib/cups/filter/brlpdwrapperdcp130c && cupsd -t` gate before `CUPS-Accept-Jobs`.
- CONFIRMED 2026-12-08: `ensure_filter_ready()` gates both `configure_printer()`
  queue-open paths (main `lpadmin -P` + `lpinfo -m` driver path) immediately
  before `cupsenable`/`cupsaccept`: filter must exist AND be executable, then
  `cupsd -t`; either failure returns 1 and the queue never opens. Live: gate
  passes (`-rwxr-xr-x` filter, `cupsd -t` OK), queue idle and undisturbed.
  Tests: `tests/test_filter_gate.bats` 8/8 (missing/non-executable filter and
  `cupsd -t` failure all refuse `cupsaccept`).

## 7. `printer-uuid` rotation / Android phantom duplicates (already fixed, needs one doc line)

- Fixed in `5cbdcb4/aa806ec` (persist `/etc/brother_dcp130c_printer_uuid`, update-in-place). Tonight proves it held (same UUID `1915fbfe-...` across Jobs 58/59, no dupes in pcap TXT).
- Remaining: README already says clear Android cache once after upgrading — keep it, no code.

## Acceptance for this bundle

- One `sudo ./install_printer.sh` run on Pi 2B: `cupsd -t` clean, zero `Bad resolution`, `page_log` written, 2x `verify_queue.sh --yes` with zero `usblp removed` in `dmesg`, `Get-Jobs` no longer limited, B&W+color both ok.
