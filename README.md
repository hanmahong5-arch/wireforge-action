# Wireforge SR2026 Address Check — GitHub Action

Fail your CI when outbound **ISO 20022** payment messages are not **SR2026
structured-address ready**. CBPR+ SR2026 makes a structured debtor/creditor
postal address (`TwnNm` + `Ctry` in dedicated `PstlAdr` fields) **mandatory on
2026-11-14**; messages that still carry the address as free-text `AdrLine`
blobs face rejection and repair queues after the deadline.

This action downloads a pinned, checksum-verified [`wf`](https://github.com/hanmahong5-arch/wireforge-core)
binary and batch-scans your message store. It runs entirely on the runner —
**no message ever leaves your infrastructure**.

> **Scope, honestly.** This is a structural presence **DETECTOR** for the one
> cited SR2026 rule. It is **not** a full CBPR+ validation and makes **no**
> certification claim. Supported message types: pacs.008.001.08 /
> pacs.004.001.09 / pacs.003.001.08 / pain.001.001.09 (auto-detected).

## Usage

```yaml
name: sr2026
on: [push, pull_request]
jobs:
  address-gate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: hanmahong5-arch/wireforge-action@v1
        with:
          path: outbox/           # a directory (one level, *.xml) or explicit file(s)
```

The step **fails the job** when any message is non-compliant, so the deadline
gate lives in your pipeline. A rich table lands in the job summary, and a
per-party `remediation` note tells you exactly which structured field is
missing and how to fix it.

### Report-only (warn without failing)

```yaml
      - uses: hanmahong5-arch/wireforge-action@v1
        with:
          path: outbox/
          fail-on-noncompliant: 'false'   # non-compliance is reported, not fatal
```

Unreadable / unparseable inputs (gate `had_errors`) still fail the job even in
report-only mode.

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `path` | yes | — | File(s) or a directory to scan. A directory is scanned one level for `*.xml`. Space-separate multiple paths. |
| `version` | no | `v0.1.0` | `wireforge-core` release tag providing the `wf` binary. |
| `fail-on-noncompliant` | no | `true` | Set `false` to report-only. Errors still fail. |

## Outputs

| Output | Description |
|---|---|
| `gate` | `all_compliant` \| `found_non_compliant` \| `had_errors` |
| `exit-code` | Diff-style code: `0` compliant, `1` non-compliant, `2` uncheckable |
| `scanned` | Number of messages scanned |
| `non-compliant` | Number of non-compliant messages |

Example — post the outputs to a PR comment, or branch on them:

```yaml
      - id: sr2026
        uses: hanmahong5-arch/wireforge-action@v1
        with:
          path: outbox/
          fail-on-noncompliant: 'false'
      - if: steps.sr2026.outputs.gate == 'found_non_compliant'
        run: echo "::warning::${{ steps.sr2026.outputs.non-compliant }} message(s) need structured addresses before 2026-11-14"
```

## How it works

1. Resolves the release asset for the runner OS (Linux / macOS / Windows).
2. Downloads it and **verifies the SHA-256** against the published checksum.
3. Runs `wf xform address-check <path> --format json`.
4. Renders the result into the job summary and sets step outputs.
5. Exits with the diff-style gate code.

Pin to a released `version` for reproducible runs. The underlying detector and
the CLI live in [wireforge-core](https://github.com/hanmahong5-arch/wireforge-core)
(Apache-2.0); see its [User Guide](https://github.com/hanmahong5-arch/wireforge-core/blob/master/docs/user-guide.md)
for the local CLI, the MCP server, and the full honesty statement.

## License

Apache-2.0. Test fixtures under `test/fixtures/` are **SYNTHETIC**,
hand-authored, and not production data.
