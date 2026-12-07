# PLAN: IPP Encryption (IPPS / TLS) for Brother_DCP_130C

Branch: `feature/stable-printer-uuid` (base `5cbdcb4`)
Date proven: 2026-12-07 CET (A52s SM-A528B @ 192.168.0.23 -> Pi 192.168.0.54)

## 1. Proven problem (tonight, not theory)

- Android Default Print Service discovery worked, job submission did not until user tapped "Allow unencrypted".
- pcap `/tmp/android-print-183104.pcap` (75s, `port 631 or 5353 or 9100`): 56 packets, **all mDNS 5353, zero TCP 631**.
  - `18:31:36` A52s queries `PTR _ipp._tcp.local?`, `_ipps._tcp.local?`, `_privet?`, `_pdl-datastream?`
  - `18:31:37` Pi answers both `_ipp` + `_ipps`:
    `rp=printers/Brother_DCP_130C`, `pdl=pdf/postscript/jpeg/png/pwg-raster/urf`,
    `URF=V1.4`, `mopria-certified=1.3`, `TLS=1.2`, `A 192.168.0.54`
  - A52s re-queries `_ipp/_ipps` 3x more, never opens `192.168.0.54:631`.
- CUPS agreed: `access_log` 0 bytes since Dec 5, `error_log` only `Get-Jobs` at 18:26:51/58. No `Validate-Job`.
- After user allowed unencrypted: immediate success
  - `18:33:57 Validate-Job ok + Print-Job 49842B (Job 58, then Cancel-Job by phone after 5s)`
  - `18:34:31 Validate-Job ok + Print-Job 52527B (Job 59, completed 18:36:37)`

Conclusion: phone stopped before IPP = pending "print unencrypted?" prompt. Aligns 1:1.

## 2. Root cause on Pi side

- `cupsd.conf`: **no** `ServerCertificate`, `ServerKey`, `Encryption` directives (= `DefaultEncryption IfRequested`).
- `/etc/cups/ssl/` has `BrotherDCP130C.crt/key` (Feb 14 2026, self-signed) but **not wired as `server.crt/key`**, so CUPS cannot do trusted TLS.
- CUPS/Avahi still advertises `_ipps._tcp` (Secure Internet Printer seen in `avahi-browse`), so Android tries IPPS first, fails trust/hostname (`BrotherDCP130C.local` vs IP), falls back to plain `_ipp` -> Android 13+ permission dialog.
- If user misses the dialog, zero packets to 631. Looks like "printer dead".

## 3. Goal

- First-try print from Android/iOS/macOS without a scary/missed prompt on trusted LAN, while keeping a sane security posture.
- No regression: USB backend, BRMonoColor patch, stable-UUID, `ServerAlias *` all keep working.

## 4. Options (pick one, recommendation first)

**A. Documented-unencrypted (Recommended, minimal, matches LAN threat model).**
- Keep `DefaultEncryption IfRequested`, explicitly **disable `_ipps` advertisement** so clients do not try TLS first and do not get a trust error, only the single "unencrypted" allow-once prompt.
- CUPS cannot disable `_ipps` per-queue via stock directives; practical routes:
  1. Do not advertise `TLS=1.2` in TXT (requires CUPS 2.4+ `BrowseLocalProtocols dnssd` + PPD without TLS hint, or Avahi service override), OR
  2. Keep both but add one-time Android onboarding to README/INSTALL_PRINTER.md with screenshots.
- Pros: zero cert management. Cons: still one prompt per phone.

**B. Proper self-signed IPPS (Recommended if we want zero prompts after one CA install).**
- Generate `server.crt/key` in `/etc/cups/ssl/`, set in `cupsd.conf`:
  `ServerCertificate /etc/cups/ssl/server.crt`
  `ServerKey /etc/cups/ssl/server.key`
  `DefaultEncryption IfRequested` (allow fallback) or `Required` on `/printers` only.
- Publish CA to repo docs, add Android/iOS "install CA" steps, set cert SANs: `BrotherDCP130C.local`, `192.168.0.54`.
- Pros: IPPS works, no per-print prompt after CA trust. Cons: per-phone CA install.

**C. Force-encryption (NOT recommended for DCP-130C LAN).**
- `DefaultEncryption Required` breaks old clients and Mopria fallback. Do not do without B.

## 5. Implementation steps (`install_printer.sh`)

1. `ensure_ipp_encryption_mode()` new function, called from `setup_cups_service()` after `ServerAlias` block:
   - Detect mode flag: `--encryption=unencrypted|self-signed` (default `unencrypted`, preserves current behavior).
   - Unencrypted mode: ensure `DefaultEncryption IfRequested` present (append if missing), log that `_ipps` TXT `TLS=1.2` is cosmetic (cite this file).
   - Self-signed mode: `openssl req -x509 -nodes -days 825 -newkey rsa:2048 -keyout /etc/cups/ssl/server.key -out /etc/cups/ssl/server.crt -subj "/CN=BrotherDCP130C.local" -addext "subjectAltName=DNS:BrotherDCP130C.local,IP:192.168.0.54"`, `chmod 640`, `chgrp lp`, set `ServerCertificate`/`ServerKey` in `cupsd.conf` idempotently, restart CUPS.
2. `verify` block: `ipptool -v ipp://localhost:631/printers/Brother_DCP_130C get-printer-attributes.test` must return `successful-ok` in both modes; in self-signed mode also `ipps://...` with `-X` trust must succeed.
3. Docs: update `INSTALL_PRINTER.md` Table of Contents + new section "IPP encryption mode", update `README.md` Android troubleshooting ("allow unencrypted once" + where the dialog hides).
4. Tests (bats, follow `tests/test_*.bats` pattern):
   - `test_ipp_encryption.bats`: unencrypted mode leaves `DefaultEncryption IfRequested`, does not duplicate lines on re-run; self-signed mode creates cert files with SANs and `cupsd -t` passes.
   - Mock `cupsd.conf` in `$TEST_TMPDIR`, reuse `test_helper.bash` `source_functions`.
5. Manual acceptance on Pi + A52s:
   - `sudo ./install_printer.sh --encryption=unencrypted`, clear Android cache once (`Settings > Apps > Default Print Service > Clear Cache`), print -> expect `Validate-Job + Print-Job` first try after one Allow.
   - `sudo ./install_printer.sh --encryption=self-signed`, install CA on A52s, print -> expect zero prompts, `ipps` in pcap.

## 6. Rollback

- Re-run with opposite `--encryption` flag; function must remove/replace only lines it added (guard with `# --- Brother IPP encryption ---` markers). Restart CUPS, `cupsd -t`.

## 7. Evidence to keep

- Keep redacted pcap summary + `access_log` snippets (18:31 mDNS-only vs 18:33 Validate/Print) in PR description. Do not commit raw pcaps with hostnames.
