#!/usr/bin/env bash
# Wireforge SR2026 Address Check — composite-action runner.
#
# Downloads a pinned, checksum-verified `wf` release binary, scans the given
# ISO 20022 message(s) for the CBPR+ SR2026 structured-address rule
# (TwnNm + Ctry in dedicated PstlAdr fields, mandatory 2026-11-14), renders a
# job summary, sets step outputs, and exits with wf's diff-style gate code.
#
# Scope, honestly: this is a structural presence DETECTOR for that ONE cited
# rule. It is not a full CBPR+ validation and makes no certification claim.
#
# Two output modes, so the action works against whatever `wf` version is
# pinned:
#   * JSON mode (wf >= 0.2.0): rich per-party table + remediation + full
#     step outputs, from `--format json`.
#   * Text mode (wf 0.1.0):    the core gate still works — the diff-style exit
#     code (0/1/2) is the source of truth — with a plain-text summary and
#     counts derived from the exit code / summary line.
#
# Portable across GitHub-hosted runners (Linux / macOS / Windows) and local
# shells: RUNNER_OS falls back to `uname`; GITHUB_STEP_SUMMARY / GITHUB_OUTPUT
# are written only when set (otherwise the summary goes to stdout), so the
# script can be exercised end-to-end off a runner. Avoids bash-4-only syntax
# so it runs on the macOS runners' bash 3.2.

set -uo pipefail

VERSION="${WF_VERSION:-v0.1.0}"
SCAN_PATH="${WF_PATH:?wireforge-action: the 'path' input is required}"
FAIL_ON_NONCOMPLIANT="${WF_FAIL_ON_NONCOMPLIANT:-true}"
REPO="hanmahong5-arch/wireforge-core"

# --- Resolve the release artifact for this platform ------------------------
os="${RUNNER_OS:-$(uname -s)}"
case "$os" in
  Linux*)                         target="x86_64-unknown-linux-gnu"; ext="tar.gz"; bin="wf" ;;
  macOS|Darwin*)                  target="aarch64-apple-darwin";      ext="tar.gz"; bin="wf" ;;
  Windows*|MINGW*|MSYS*|CYGWIN*)  target="x86_64-pc-windows-msvc";    ext="zip";    bin="wf.exe" ;;
  *) echo "wireforge-action: unsupported OS '$os'" >&2; exit 3 ;;
esac

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT
archive="wf-${VERSION}-${target}.${ext}"
base="https://github.com/${REPO}/releases/download/${VERSION}"

# --- Download binary + checksum --------------------------------------------
echo "wireforge-action: downloading ${archive} (${VERSION})" >&2
if ! curl -fsSL --retry 3 -o "$workdir/$archive" "${base}/${archive}"; then
  echo "wireforge-action: could not download ${base}/${archive} — is version '${VERSION}' a published release with binaries for ${target}?" >&2
  exit 3
fi
if ! curl -fsSL --retry 3 -o "$workdir/$archive.sha256" "${base}/${archive}.sha256"; then
  echo "wireforge-action: could not download the checksum for ${archive}" >&2
  exit 3
fi

# --- Verify SHA-256 (handles both `hash  file` and bare-hash formats) ------
expected="$(grep -oiE '[0-9a-f]{64}' "$workdir/$archive.sha256" | head -1 | tr 'A-Z' 'a-z')"
actual="$(sha256sum "$workdir/$archive" | grep -oiE '[0-9a-f]{64}' | head -1 | tr 'A-Z' 'a-z')"
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
  echo "wireforge-action: SHA-256 mismatch for ${archive}" >&2
  echo "  expected: ${expected:-<none found in .sha256>}" >&2
  echo "  actual:   ${actual}" >&2
  exit 3
fi
echo "wireforge-action: checksum verified" >&2

# --- Extract ---------------------------------------------------------------
( cd "$workdir" && case "$ext" in
    tar.gz) tar xzf "$archive" ;;
    zip)    unzip -q "$archive" ;;
  esac )
wf="$workdir/wf-${VERSION}-${target}/${bin}"
if [ ! -f "$wf" ]; then
  echo "wireforge-action: wf binary not found at $wf after extraction" >&2
  exit 3
fi
chmod +x "$wf" 2>/dev/null || true

# --- Scan: prefer JSON (wf >= 0.2.0), fall back to text (wf 0.1.0) ----------
# A non-zero gate must NOT abort the script.
result_json="$workdir/result.json"
"$wf" xform address-check $SCAN_PATH --format json > "$result_json" 2> "$workdir/json_err.txt"
gate_code=$?

if jq -e . "$result_json" >/dev/null 2>&1; then
  mode="json"
  gate="$(jq -r '.gate' "$result_json")"
  scanned="$(jq -r '.summary.scanned' "$result_json")"
  compliant="$(jq -r '.summary.compliant' "$result_json")"
  noncompliant="$(jq -r '.summary.non_compliant' "$result_json")"
  errors="$(jq -r '.summary.errors' "$result_json")"
else
  # `--format` unknown (wf 0.1.0). Re-run plain; the exit code IS the gate.
  mode="text"
  result_txt="$workdir/result.txt"
  "$wf" xform address-check $SCAN_PATH > "$result_txt" 2> "$workdir/txt_err.txt"
  gate_code=$?
  case "$gate_code" in
    0) gate="all_compliant" ;;
    1) gate="found_non_compliant" ;;
    *) gate="had_errors" ;;
  esac
  # Prefer the batch summary line if present; else derive from the gate.
  line="$(grep -oE 'scanned [0-9]+ . compliant [0-9]+ . non-compliant [0-9]+ . errors [0-9]+' "$result_txt" | tail -1)"
  if [ -n "$line" ]; then
    # The line carries exactly four counts in a fixed order:
    # scanned, compliant, non-compliant, errors. Extract positionally so
    # "compliant" does not also match inside "non-compliant".
    nums=$(echo "$line" | grep -oE '[0-9]+')
    scanned="$(echo "$nums"      | sed -n '1p')"
    compliant="$(echo "$nums"    | sed -n '2p')"
    noncompliant="$(echo "$nums" | sed -n '3p')"
    errors="$(echo "$nums"       | sed -n '4p')"
  else
    scanned=1; compliant=0; noncompliant=0; errors=0
    case "$gate_code" in
      0) compliant=1 ;;
      1) noncompliant=1 ;;
      *) errors=1 ;;
    esac
  fi
fi

# --- Render the job summary ------------------------------------------------
render_summary() {
  if [ "$mode" = "json" ]; then
    jq -r '
      "## Wireforge SR2026 Address Check\n\n" +
      "Structural presence DETECTOR for the CBPR+ SR2026 rule (TwnNm + Ctry in dedicated PstlAdr fields, mandatory 2026-11-14). Not a full CBPR+ validation, not a certification.\n\n" +
      "**Gate: `\(.gate)`** (exit \(.exit_code)) — scanned \(.summary.scanned) · compliant \(.summary.compliant) · non-compliant \(.summary.non_compliant) · errors \(.summary.errors)\n\n" +
      "| File | Status | Type | Party | Verdict |\n|---|---|---|---|---|\n" +
      ([ .results[]
         | if .status == "ok"
           then ( .label as $l | .message_type as $t
                  | .rows[] | "| \($l) | ok | \($t) | \(.party) | \(.verdict) |" )
           else "| \(.label) | error | — | — | \(.error) |"
           end ] | join("\n"))
    ' "$result_json"
    jq -r '
      [ .results[] | select(.status == "ok") | .label as $l
        | .rows[] | select(.remediation != null)
        | "- **\($l)** — \(.party): \(.remediation)" ]
      | if length > 0 then "\n\n### Remediation\n\n" + join("\n") else "" end
    ' "$result_json"
  else
    printf '## Wireforge SR2026 Address Check\n\n'
    printf 'Structural presence DETECTOR for the CBPR+ SR2026 rule (TwnNm + Ctry, mandatory 2026-11-14). Not a full CBPR+ validation, not a certification.\n\n'
    printf '**Gate: `%s`** (exit %s) — scanned %s · compliant %s · non-compliant %s · errors %s\n\n' \
      "$gate" "$gate_code" "$scanned" "$compliant" "$noncompliant" "$errors"
    printf '_Pin `version: v0.2.0` or later for a per-party table and remediation guidance._\n\n'
    printf '```\n'
    cat "$result_txt"
    printf '```\n'
  fi
}

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  render_summary >> "$GITHUB_STEP_SUMMARY"
else
  echo "----- job summary (GITHUB_STEP_SUMMARY unset; printing to stdout) -----"
  render_summary
  echo "-----------------------------------------------------------------------"
fi

# --- Step outputs ----------------------------------------------------------
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "gate=${gate}"
    echo "exit-code=${gate_code}"
    echo "scanned=${scanned}"
    echo "compliant=${compliant}"
    echo "non-compliant=${noncompliant}"
    echo "errors=${errors}"
  } >> "$GITHUB_OUTPUT"
fi

# --- Exit policy -----------------------------------------------------------
# gate 2 (uncheckable inputs) always fails. gate 1 (non-compliant) fails unless
# report-only. gate 0 passes.
case "$gate_code" in
  0) echo "wireforge-action: all ${scanned} message(s) are SR2026-compliant." >&2; exit 0 ;;
  1)
    echo "wireforge-action: ${noncompliant} of ${scanned} message(s) are non-compliant." >&2
    if [ "$FAIL_ON_NONCOMPLIANT" = "false" ]; then
      echo "wireforge-action: report-only mode — not failing the job." >&2
      exit 0
    fi
    exit 1
    ;;
  *) echo "wireforge-action: ${errors} input(s) could not be checked." >&2; exit 2 ;;
esac
