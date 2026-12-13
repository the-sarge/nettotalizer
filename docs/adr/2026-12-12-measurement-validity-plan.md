# Measurement validity implementation plan

2026-12-12 · [NT26](2026-12-12-architecture-deepening-program.md) · Track 3 of 3 · Accepted, implementation pending · R1 independent · R2 needs [W1](2026-12-12-interface-window-plan.md) · [Vocabulary](../../GLOSSARY.md)

**Scope and history.** Start from the merged [sampler parsers (PR #7)](https://github.com/the-sarge/nettotalizer/pull/7). The older [closed extraction (PR #3)](https://github.com/the-sarge/nettotalizer/pull/3) is superseded. No unmerged code or unresolved review is needed. [W1](2026-12-12-interface-window-plan.md) owns BSD failures and eligibility of the interface delta estimate.

## Goal and current shape

Keep the evidence that distinguishes measured zero, missing data and incomplete measurement at the reader that can tell them apart. A single formatter already writes the network summary. Once a reader has substituted zero, a later formatter cannot recover the missing fact.

Verified 2026-12-12. `nettotalizer:93–101,759–769,863–869,886–893` prints both Linux counters at tracer END but accepts missing or partly numeric output as a number. `tests/unit.sh:225–233` expects missing values to become zero. At `nettotalizer:576–619` a macOS row counts as sampled before its counters are checked. `nettotalizer:689–725` selects an estimate ahead of the no-samples warning. `README.md:119–138,211–219` documents the successful summary and warned zero when a short command escapes observation.

## Decision and slice graph

Each reader owns validity of its own observations. Deliver evidence through a private return status and the smallest fields needed by that platform, with no new cross-platform record. The platform runner owns the warning and whether to invoke `print_summary`. Capture reader status before a separate shell read can mask it. The measured command status remains independent. Keep stdout clean and put warnings before a summary on stderr. Preserve existing warnings for readiness timeout even when a later count is usable. Neither slice changes startup, shutdown or when samples are taken.

| Slice | Disposition and delivery | Blocked by | Temporary seam |
|---|---|---|---|
| R1 | New · distinguish missing Linux totals from measured zero | None | None |
| R2 | New · distinguish malformed macOS samples from silence | W1 | None |

## Implementation slices

### Slice 1. R1 Preserve missing Linux tracer totals

**Deliver and own.** New, no blockers. The existing Linux reducer owns final values for the two markers the bundled tracer emits. Track the last matching record for each direction independently, including an invalid final record. Ignore readiness and unrelated lines. Never borrow an earlier value to repair a malformed final record. In `run_linux`, two usable totals including explicit zeroes produce the usual three lines. If one is missing or malformed, warn which direction failed and include the other known amount in the diagnostic. If neither survives, warn that measurement failed. Withhold the ordinary numeric summary in both failure cases. Keep early unmeasured execution and the actual command exit code. Document the change for scripts consuming stderr in the README.

**Representation and closure.** Canonical subset owned by `parse_bpftrace_totals`. Recognize the exact RX or TX marker at line start as the first token and require one unsigned decimal count with no extra fields before conversion. The bundled END output defines the successful representation. Existing supported counter arithmetic applies. No generic tracer grammar. Closure not triggered. This is one reducer with a directly enumerable pair of fields and one presentation site. Ordinary focused tests distinguish the reachable output classes.

**TDD and budget.** First compare READY alone against explicit zeroes with `tests/unit.sh:225–233`, replacing the old missing-value expectation. Preserve last-record-wins. Cover one missing TX with RX 1536 and one invalid last RX after a valid RX with known TX. At the `tests/smoke.sh:91–145,202–215` fake-tracer seam, exercise silent END loss after readiness and a partial result with a nonzero measured command status. Assert the warning, retained known count when applicable, no normal summary, stdout and original status. Keep the complete-output and startup-failure controls. The reader tests catch coercion. The runner tests catch swallowed reader status. Neither establishes probe coverage on a live kernel.

**Blast radius and audit.** Only the private reducer, Linux presentation and related tests and documentation change. Adopt the reader's own decision and retain the existing tracer, privileges, wait behavior, formatting and complexity. A trace failure can now produce fewer lines, a deliberate compatibility change. No transitional seam. Dispatch this slice, common decisions and gates, `nettotalizer:93–101,728–769,817–893`, the cited tests, `README.md:119–138,221–224` and `tests/linux.sh:79–101`. No governing diff. This is one marker protocol and one runner. Stop if supported successful tracer output cannot be distinguished from absent markers without altering the tracing program, privilege policy or shutdown.

### Slice 2. R2 Distinguish damaged macOS samples from no observations

**Deliver and own.** New, blocked by W1. A damaged stream can leave no process count. Deciding whether it has a usable fallback requires W1's validated pair. Today's missing baseline can substitute a false interface total. R1's Linux protocol and W2's placement of the closing read have no role in deciding whether an existing pair is usable.

The macOS reducer owns data row validity, per-PID maxima and the distinction between no observations and unusable observations. Preserve repeated headers, column order discovery and PID deduplication across exec. Treat a row with a missing or invalid counter as damaged. Exclude that row from ordinary two-direction aggregation. Preserve separately observed directional evidence for diagnostics when possible, without double-counting a PID or inventing the other direction. A damaged-only PID with both directions seen in separate incomplete rows still does not supply a complete sample.

The macOS runner owns the following selection order. Use only complete rows for the process RX threshold input, with zero as the comparison input when no complete sample exists. Apply the existing fallback threshold to the W1 pair. A selected estimate replaces both directions and its warning takes precedence. Without a selected estimate, including a valid interface delta below threshold, use the following dispositions. Update the README to explain these exceptions.

| Stream without selected fallback | Runner output | First evidence |
|---|---|---|
| Complete rows including genuine zero | Usual summary without a missing-data warning | Existing zero and PID fixtures |
| Empty input or valid headers only, with no damage | Keep documented no-samples warning and zero summary | Existing fast-command smoke |
| Usable complete observations plus damaged rows | Warn of incomplete coverage, summarize only the complete observations | Two PIDs with one damaged row |
| Damaged rows alone, one usable direction | Warn including known directional evidence, omit ordinary summary | Missing TX with valid RX |
| RX and TX only in separate incomplete rows | Warn of unavailable measurement, include both separately observed amounts in the diagnostic and omit ordinary summary | Disjoint partial rows for one PID |
| No usable direction in damaged input | Warn of unavailable measurement, omit ordinary summary | Invalid counters or a malformed header alone |

**Representation and closure.** Canonical subset owned by `parse_nettop_samples`. Recognize the existing simple comma-separated one-shot tables with unique exact `bytes_in` and `bytes_out` column names, a process key and unsigned decimal counters. Re-establish column positions per header. No stale indexes across a malformed header. Count nonempty unusable records as damage, including an unusable header, while ignoring blank lines. Keep the existing key rule and independent maxima for complete observations. Exclude general quoted CSV dialects and attribution of unsampled activity. No completeness claim extends beyond observed rows. Closure not triggered. The finite evidence table and one precedence test exercise a single reduction and selection chain directly. No lifecycle or authority change.

**TDD and budget.** Start with `tests/unit.sh:236–256` distinguishing a damaged row from a sampled zero and an empty capture. Use one representative per table disposition using malformed-header-only input for the unusable-header outcome and one invalid repeated header to exercise column reset. Keep reordered columns and renamed PID controls. Extend `tests/smoke.sh:284–322,609–704` through the real runner with damaged-only output and an unavailable estimate, mixed rows, and one eligible W1 fallback. Assert warning precedence, summary presence, preserved stdout and nonzero command status. The fixtures can verify the selection and count, without assessing native polling completeness.

**Blast radius and audit.** Adopt local parsing in the existing reduction pass, bounded by distinct observed keys. The caller still selects a single source. No new worker, persistent observation, threshold, CLI option or second parser. Dispatch this slice, common decisions and gates, W1's eligibility contract and only its result and fallback call-site diff, `nettotalizer:576–634,689–725` plus `README.md:119–138,211–219` and the cited tests. If W2 has landed include only the relocated result use. One parser and its decision table fit one context. Stop if a known successful native row requires a different representation, a new sampling protocol or a different attribution policy.

## Alternatives and slice audit

| Do not do this | Reason | Revisit if |
|---|---|---|
| Add a universal result object or central warning engine | One formatter exists and only readers know whether evidence was lost. | A second consumer requires shared source and completeness data. |
| Add JSON or confidence percentages | Neither is needed for the accepted output. There is no validated confidence model. | An explicit output requirement or defensible statistical model exists. |
| Silently fill missing fields or suppress the documented warned zero for empty macOS captures | The former fabricates evidence. The latter breaks a deliberate compatibility convention. | Silent substitution — none: rejected on merit. Revisit warned zero if the documented convention changes. |
| Split either reducer from its caller | A smaller parser-only edit can still lose invalidity at the shell read and produce a false normal summary. | none: rejected on merit |
| Merge R1 with R2, or fold R2 into W1 | The common goal does not require coupling distinct input languages or the separate observation window. Each reader has an independent public failure case. | none: rejected on merit |

## Acceptance criteria

- [ ] R1 distinguishes an explicitly measured zero from missing or invalid final markers and reports a surviving direction without a fabricated total.
- [ ] R2 preserves valid aggregation and warned empty captures, reports damaged observations as specified and defers to an eligible warned estimate.
- [ ] The named runner fixtures preserve command streams and status and retain the normal three-line successful output.

## Validation gates

Reading and reporting are shipped behavior. Field validation is required safety enforcement for the reporting invariant. Unit tests, smoke fixtures and CI are verification aids. Documentation of usage describes shipped behavior. Plan, receipt and tracker records are process metadata. No maintained-aid exception, temporary migration, durable authority, schema, permission change or untraced effect. Preserve program guardrails.

Run `bash -n nettotalizer` and `task check` including units, then `task ci` and the required `ci-required` job. Terminate at the named representative cases and ordinary gates. Existing native Linux and macOS integrations remain useful for successful output, without making a new platform, repeated sampling, mutation or hosted experiment a requirement.

## Operating discipline

The shared REVIEW-LOOP and CONTRACT-CLOSURE protocols supplied by `$implement-architecture-slice` govern representation, artifacts, evidence limits, family closure, precise-root comparisons across review and verification, diagnosis before reruns, approach stops, review and verification, base updates, exact-head local certification, same-head post-ready CI, merge, journal and pointer-based tracking. Repository `Review-loop exception:` entries — none. Use shared DESIGN-COST for scoped re-audits. Each slice has one initial review and at most one ordinary replacement under that protocol. Stop on a representation mismatch or a change in owner, approved outcome or single-PR scope. Keep the current contract in this plan and receipts in the discussion.
