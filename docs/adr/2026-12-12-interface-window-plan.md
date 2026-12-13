# Interface measurement implementation plan

2026-12-12 · [NT26](2026-12-12-architecture-deepening-program.md) · Track 2 of 3 · Accepted, implementation pending · W1 independent · W2 also needs [L2](2026-12-12-command-lifecycle-plan.md) · [Vocabulary](../../GLOSSARY.md)

**Scope and history.** Start from the merged [shared reader (PR #8)](https://github.com/the-sarge/nettotalizer/pull/8) and [fallback decision (PR #10)](https://github.com/the-sarge/nettotalizer/pull/10). Keep the single header-based parser. The separate parsers proposed in [closed PR #3](https://github.com/the-sarge/nettotalizer/pull/3) are superseded. No outstanding implementation diff or unresolved review is required.

## Goal and current shape

Give the interface measurement module two operations. Begin captures a named starting reading. Finish consumes it and yields either a usable change or the reason it is unavailable. Each platform controls when to call them and how to present the result.

Verified 2026-12-12. `nettotalizer:372–460` resolves the default interface, locates byte columns from the right, coerces fields to numbers and floors counter decreases. The macOS reader substitutes zeroes on failure, explicitly tested in `tests/unit.sh:300–334`. BSD uses a per-interface read and prints zero after closing failure at `nettotalizer:896–934`. The current macOS start at `nettotalizer:528–546` is close to release, but `nettotalizer:350–354,570–574,689–716` stops the sampler and reduces the CSV before taking the second reading. Missing the first reading can turn an interface's accumulated traffic into a single command's estimate. Cleanup traffic can also replace observed process bytes.

## Decision and slice graph

| Slice | Disposition and delivery | Blocked by | Temporary seam |
|---|---|---|---|
| W1 | New · usable measurements through both callers | None | None |
| W2 | New · close at command exit on macOS | W1 and L2 | None |

Keep the estimate explicitly qualified. A working interface can include unrelated host traffic. Preserve the existing receive thresholds in `nettotalizer:621–634` and select both directions from the same source. Keep the selected interface name even if the default route changes. A matching name cannot establish physical continuity. Detect observable decreases, without attempting to infer hidden resets.

## Implementation slices

### Slice 1. W1 Validate interface readings on macOS and BSD

**Deliver and own.** New, no blockers. Begin resolves the route once and reads the counters. Preserve macOS `netstat -ibn` and BSD `netstat -ibn -I`. Finish reads the same name. The shared module owns reading validity and subtraction, including actual tool failure even if a pipeline produces output. A missing name, absent row, failed read, unusable field or decrease disables the estimate. Retire the zero substitution and the reset-to-zero semantics on this path. An unchanged pair or a real starting zero is valid. A single trustworthy direction can inform a warning, never an ordinary two-direction total. Keep the capture points unchanged until W2.

On macOS, unavailable interface evidence leaves the process-scoped count and existing no-samples convention intact. No warning about an unused failed fallback is needed. A selected estimate replaces both process counts and warns that the named interface can include unrelated traffic. Describe a possible undercount without claiming the difference proves it. Update the affected warning assertions (absence at `tests/smoke.sh:651`, presence at `tests/smoke.sh:695`). On BSD, retain foreground execution, warning and no summary on missing baseline. On a failed close or reset, warn, include a surviving known directional difference if independently calculable, and omit the ordinary numeric summary. Preserve the exit code. Document the intentional BSD change and estimate warning in the README in this slice.

**Representation.** The shared reader owns a canonical subset of command output. Accept the existing whitespace tables with an unambiguous Ibytes and Obytes header and a matching interface row. Preserve header-relative trailing offsets, missing address on utun, first link-row preference and first matching row when no link row exists. Reject an invalid selected row rather than switching to an address-family row. Check the alignment before indexing from the right. For the supported Name/Mtu/Network/Address prefix accept a full-width row with a present address and its complete header-sized suffix, including compact BSD with just the two counters. Permit one fewer field only for a link row with omitted Address, numeric first packet counter in position four and the complete remaining counter suffix. Require the full-width address slot to be distinguishable from a decimal counter. Reject ambiguous rows, unmatched lengths and shifted suffixes. A standard en0 row retaining its hardware address but missing Coll cannot be an addressless row. Require resolvable distinct counter fields containing unsigned decimal digits before numeric conversion. Preserve exact integer readings and differences through 2^53 − 1, including values above 32 bits. Check this bound before lossy conversion and treat out-of-range readings as unavailable. Do not claim unrestricted precision or support for arbitrary netstat formats. Use the existing route lookup as the name source. Per invocation only, no new authority across restarts.

**Contract closure.** The two adapters and two consumers can silently convert a failed observation into a normal public total. Only two usable readings of the same named interface with nondecreasing counters authorize an estimate. The module enforces eligibility, then each platform owns its response.

| Class | Expected disposition and enforcement | First evidence | Status |
|---|---|---|---|
| Linked, addressless or BSD layout | Reader selects the intended counters, including reordered rows | `tests/unit.sh:262–298` and existing utun and BSD smoke | Covered |
| Actual zero, unchanged or increasing pair | Shared subtraction accepts zero and positive differences | Begin/finish fixture with zero and a counter above 32 bits, plus one rejected out-of-range reading | Covered by W1 |
| Missing start then high end | Begin disables fallback, macOS retains 123 received and 45 sent, BSD runs unmeasured | Fake netstat missing first row through both runners | Rejected as invalid |
| Failed close or malformed selected field | Finish rejects estimate, BSD warns without total, macOS retains observations | Failed netstat with output and a selected en0 row missing Coll but retaining numeric neighbors. Exercise nonnumeric field loss in the one-direction fixture | Rejected as invalid |
| One counter decreases | Finish rejects pair, valid opposite delta only for a diagnostic | RX rise with TX reset through the two decision paths | Rejected as invalid |
| Default route changes | Finish uses initial name | Switch route in a sourced reader fixture, observe name and result | Covered by W1 |
| Valid fallback | macOS applies thresholds and warns, BSD reports a warned estimate | `tests/unit.sh:344–380` and `tests/smoke.sh:579–745` | Covered with warning update |
| Invisible resets, identity behind a reused name, attribution of host traffic | Outside observable domain | None | Explicit non-goal |

**TDD and budget.** Begin with the absent-baseline regression and real zero control. Use one representative per uncovered failure mode and affected decision owner in the table. Replace former wrapper and clamping assertions that encode the old behavior (`tests/unit.sh:300–342`). Parser fixtures exercise layout and field validity. Fake binaries exercise process status, time order, stdout, warnings, presence of summary and child exit. They cannot validate every operating system's native output.

**Blast radius and audit.** Adopt the two operations at the current reader, with no duplicate end state or new runtime command. Existing timing limitations remain explicit until W2. No transitional seam. The user-visible exceptions above can affect scripts expecting a numeric failure summary. Dispatch this slice, the common decisions and gates, `nettotalizer:372–460,528–546,621–634,703–725,896–934`, `README.md:194–230` and cited fixture groups. The parser and both short decision sites form a bounded context. No prerequisite diff. Stop if preserving a supported layout requires guessing fields, new tools or a new fallback policy.

### Slice 2. W2 Close the macOS window before cleanup

**Deliver and own.** New, blocked by W1 and L2. W1 supplies a single validated finish operation and result. L2 supplies a protected normal finish entry with child status saved and forwarding retired. The current stop callback also runs on cancellation and startup failure, so putting an unconditional read there would measure a command that may never have run. Only when the parent supplies L2's `normal` stop reason, have the macOS adapter consume a successful beginning immediately after the parent observes command exit, before sampler termination, waiting or CSV processing. Keep the result local for the existing selection decision. Remove the late read in the same slice. No further reading during abnormal stop. Preserve opening after readiness or timeout and before release. BSD already closes directly after foreground completion. Linux gains no measurement operation.

**Representation and closure.** Parent lifecycle owns the normal completion fact. The macOS adapter alone owns snapshot timing and W1 owns counter validity. Example-level ordering guarantee over normal finish, timeout followed by execution, pre-release abort and unavailable baseline. No exact timestamp guarantee. Closure not triggered for this relocation. A focused event-order fixture and the existing cancellation tests cover the two call sites without a new concurrency mechanism.

**TDD and budget.** First inject interface-only traffic during sampler cleanup with a fake command producing a small process count. Assert the ending read precedes cleanup and CSV reduction and the summary retains the observed count. Use one in-window positive control that still triggers the estimate. Characterize one pre-release abort without a closing read and retain the W1 failed-start case. Reuse `tests/smoke.sh:501–556,609–704` for timeout, no samples, pre-release traffic and valid fallback. Markers establish causal order, without measuring scheduling latency or real host attribution.

**Blast radius and audit.** Consume L2's parent-supplied stop reason at macOS stop entry. The `abort` reason skips the closing read. The existing final counter read moves earlier while the sampler may still be finishing. Preserve cessation of sampling when the measured PID exits and L2's interrupt-safe drain. No additional process or second read. Dispatch this slice, common decisions and gates, W1's begin/finish contract and L2's normal completion contract, only their changes to that interface and the relevant macOS stop and summary sites, plus the cited tests. This is one ordering change, with no transitional seam. Stop if closure requires another execution context, relaunching a command, changing the phase owner or waiting for cleanup to obtain the counters.

## Alternatives and slice audit

| Do not do this | Reason | Revisit if |
|---|---|---|
| Use zero for missing data, floor resets or mix directions across sources | Produces a plausible fabricated total. | none: rejected on merit |
| Resolve a new interface on exit or reconstruct traffic across networks | Counter histories differ and attribution is unavailable. | Reliable per-interface histories and a changed attribution requirement exist. |
| Introduce a third result operation or duplicate snapshot state | Finish already has the result, another lifetime increases ordering obligations. | Another independent consumer needs retained results. |
| Retune fallback thresholds | Evidence implicates the readings and interval. | Representative traces isolate a threshold error with valid readings. |
| Split W1 by platform or parser | Changing a shared reader alone leaves incompatible absent-value assumptions. A second reader duplicates validation. | none: rejected on merit |
| Merge W2 with L2 | The protected finish point is useful independently. Moving the measurement into L2 would add a dependency on W1 for a cleanup fix. | none: rejected on merit |
| Merge W1 and W2, or split W2 into opening and closing changes | One window is appealing, but W1 ships without lifecycle changes and only closing needs relocation. | none: rejected on merit |

## Acceptance criteria

- [ ] W1's valid, missing and reset fixtures distinguish a measured zero from unavailable evidence. No invalid fixture replaces a process count or prints a normally formatted BSD total.
- [ ] W2's simulated cleanup traffic cannot trigger fallback. The in-window control still can. Neither path changes the child status.

## Validation gates

Interface readings, warnings and selection are shipped behavior. Pair eligibility is required safety enforcement. Tests, CI and fixtures are verification aids. Plans and tracking are process metadata. No approved maintained aid. No schema, persisted authority, privilege or dependency change. No untraced effects accepted. W1 and W2 use the program preservation rules.

Run `bash -n nettotalizer` and `task check` including units, then `task ci` and the required `ci-required` job. Finish after the named representative cases and normal gates. The fixtures distinguish macOS and BSD dialects. No added platform sweep, mutation, repeated-run, real traffic or timing requirement.

## Operating discipline

The shared REVIEW-LOOP and CONTRACT-CLOSURE protocols supplied by `$implement-architecture-slice` govern representation, artifacts, evidence limits, family closure, precise-root comparisons across review and verification, diagnosis before reruns, approach stops, review and verification, base updates, exact-head local certification, same-head post-ready CI, merge, journal and pointer-based tracking. Repository `Review-loop exception:` entries — none. Use shared DESIGN-COST for scoped re-audits. Each slice has one initial review and at most one ordinary replacement under that protocol. Stop on a representation mismatch or a change in owner, approved outcome or single-PR scope. Keep the current contract in this plan and receipts in the discussion.
