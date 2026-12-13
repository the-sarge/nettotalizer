# Measured command lifecycle implementation plan

2026-12-12 · [NT26](2026-12-12-architecture-deepening-program.md) · Track 1 of 3 · Accepted, implementation pending · Independent start · [Vocabulary](../../GLOSSARY.md)

**Scope and history.** This plan governs delayed launch through shutdown. Retain the merged [interrupted wait correction (PR #12)](https://github.com/the-sarge/nettotalizer/pull/12) and [signal reset (PR #14)](https://github.com/the-sarge/nettotalizer/pull/14). The [development journal](../DEV-JOURNAL.md) records the abandoned job-control approach. No outstanding implementation branch or unresolved review is a prerequisite.

## Goal and current shape

Let the lifecycle decide whether an interruption cancels startup, reaches a running command or leaves cleanup to finish. The two measurement adapters should only supply readiness and own their workers.

Verified 2026-12-12. `nettotalizer:109–196` preserves stdin, uses optional Perl to reset ignored signals, and recovers interrupted waits, including a genuine exit 127. At `nettotalizer:230–278` cancellation assumes a waiting shim and may forcibly stop it. At `nettotalizer:309–354` a failed start, early adapter death and measured execution each release before changing traps. File cleanup and the macOS notification can run after release under cancellation policy. A command choosing 42 on TERM can therefore yield 143. The ordinary late-signal test at `tests/smoke.sh:384–443` misses that interval.

At `nettotalizer:212–228,468–501,570–574,728–757` the parent can sweep its own jobs during cancellation, the sampler manages its nested nettop process, and normal stops ignore wait failures. A signal during shutdown can interrupt a wait and leave a live worker. These are distinct obligations. Release commits permission to run. Shutdown completes owned waits after command status is known.

## Decision and slice graph

Keep callback-based adapters and the existing foreground group. The parent Bash lifecycle owns the phase, pending interruption and command status. Adapters report facts and perform their own stop operations. Use the shell's existing trap and wait mechanisms. No extra job, helper process, permanent control channel or public option. Synchronous BSD and pre-launch execution without a gate stay unchanged.

| Slice | Disposition and delivery | Blocked by | Temporary seam |
|---|---|---|---|
| L1 | New · safe release and forwarding | None | None |
| L2 | New · protected shutdown and reaping | L1 | None |

## Implementation slices

### Slice 1. L1 Release the measured command safely

**Deliver and own.** New slice. No blockers. In `run_measured_command_lifecycle` converge the three gated paths on a single release and command wait. Preserve each warning, measurement-started outcome and whether stop belongs before release or after exit. A readiness timeout still measures. Before attachment completes, retain cancellation, stopping the adapter and reaping the shim. The existing early unmeasured execution path must still invoke the command once.

The parent enters release before attempting the FIFO write. During the handoff record trapped INT or TERM without killing the reader. Resolve the actual write outcome before unlinking, notifying the sampler or exposing another callback. On success commit running, handle a pending interruption through forwarding and retain the normal wait. A newly arriving signal sees the committed phase. Consume pending state once. Coalesced signals need no replay count. Signal delivery before the child restores its dispositions remains best effort. Use the existing background shim as the sole consumer of a valid release line. EOF or a failed read gives no permission to exec. A definite failure of the release exchange cleans up, warns and fails without launching another copy. Preserve a pending cancellation's 130/143, otherwise preserve the failed shim's nonzero setup status. If delivery is uncertain, never retry the command or force-kill an assumed shim. Resolve the original child through its wait or stop for a decision if its ownership cannot be established.

**Representation and closure.** Supported actors are the wrapper, its private single-reader FIFO, shim, one adapter and measured command under non-interactive Bash 3.2 or newer. Bash owns the trap, FIFO read/write results and child wait status. The lifecycle interprets only the existing newline release protocol and INT/TERM visible to the parent. Canonical subset for the release token, example-level evidence for interleavings. A wrong phase can terminate a real command through separately reachable branches. The invariant is that cancellation of the waiting shim ends when permission to run commits.

| Semantic class | Disposition and enforcement | First evidence | Status |
|---|---|---|---|
| Waiting, before release | Lifecycle aborts, reaps and returns 130/143 | Existing pre-ready INT/TERM smoke | Covered |
| Signal during release | Lifecycle defers the decision until the write resolves | Inject TERM inside release, observe one launch and child's chosen result | Covered by L1 |
| Successful release through measured or timed-out start | Parent forwards before post-release work | Hold the real after-release callback until child handler is ready, send TERM and expect 42 | Covered by L1 |
| Start fails or adapter dies before ready | Same parent transition after early stop, without summary | Inject during gate cleanup on the unmeasured path, characterize both readiness outcomes | Covered by L1 |
| Missing permission or failed exchange | Shim rejects EOF, lifecycle does not replay | Failed read with a launch marker, failed write with no second invocation | Rejected as invalid |
| Running or interrupted wait | Existing wait owns recovery, including 127 | `tests/unit.sh:64–211` and late-signal smoke | Covered |
| Uncatchable signals, arbitrary stale FIFO peers or pre-exec INT delivery guarantee | Outside supported exchange | None | Explicit non-goal |

**TDD and budget.** Start with the after-release failure, then one deterministic fixture per uncovered disposition above. Use sourced lifecycle hooks for ordering and failure injection, and a real gated child with a readiness marker for signal and exit-code evidence. A stub alone cannot demonstrate signal delivery. Existing smoke covers the Perl fallback, process group, closed and piped stdin, timeout and adapter loss. No timing threshold or probability claim.

**Blast radius and audit.** Adopt the owner's design above. It replaces duplicate transitions with one parent decision. The adapter callback interface and Linux privilege split stay intact. No extra steady-state I/O. The existing startup sweep and normal stop keep their roles. L2 separately protects interrupted shutdown. No new cleanup policy belongs in L1. No new transitional seam. Dispatch this slice, common decisions and gates, `nettotalizer:109–355,528–574,674–687,875–888` and the cited test groups. The change fits one context because adapter internals stay fixed. Stop if avoiding a double launch requires a new handshake, process group or dependency.

### Slice 2. L2 Finish measurement shutdown after interruptions

**Deliver and own.** New slice blocked by L1. Extend L1's single parent phase transition from the common command wait to finishing. Without it a second trap policy would have to reconcile three independent release paths. As soon as the command has been reaped, preserve its actual status, retire its forwarding target and protect normal finish before running adapter work. At that entry the child is gone, the status is saved and the adapter has yet to stop. W2 will use this point. No callback is owed to an adapter already stopped before release.

The parent owns the command and its direct adapter job, using adapter stop functions in the parent shell. The macOS sampler owns its active nettop job. Finish outstanding owned waits when a trapped signal interrupts cleanup. Distinguish an interrupted wait from a reaped worker's own signal status. Repeated or late INT/TERM during finishing cannot restart release, forward to a retired PID, replace the saved result or trigger duplicate stops. Keep normal Linux INT for END output and macOS sampler TERM with nested cleanup. Preserve startup cancellation's TERM and registration coverage, including the interval between background launch and PID assignment. Retain the existing wrapper-local cancellation sweep unless equivalent ownership over that interval is demonstrated. Keep EXIT file cleanup. No new process registry.

**Representation and closure.** Bash owns direct child identity, trap observations, job liveness and wait status. The parent interprets its own children and the sampler interprets its nested child. Example-level interleavings for cooperative existing adapters and wrapper-directed INT/TERM. A discarded wait can leave jobs alive across distinct cleanup contexts. Each owner must finish its own outstanding reap without changing the measured command result.

| Semantic class | Disposition and enforcement | First evidence | Status |
|---|---|---|---|
| Startup abort or early stop | Existing cancellation covers registration and pre-release cleanup | Existing Linux and macOS pre-ready fixtures and failed starts | Covered |
| Reaped command, idle or already exited adapter | Parent retires command and preserves its result, no duplicate action | Characterize early adapter exit with a nonzero child result | Covered by L2 |
| Parent wait interrupted with live sampler | Parent finishes wait without forwarding | TERM during controlled stop, delayed acknowledgement, worker gone and original 42 returned | Covered by L2 |
| Nested sample active | Sampler finishes nettop cleanup | Fake hanging sample released by shutdown, verify both jobs gone | Covered by L2 |
| Linux tracer draining | Linux stop preserves normal INT and consumes final totals after wait | Interrupt one controlled tracer drain, assert END totals and child status | Covered by L2 |
| Hostile worker ignoring shutdown indefinitely, orphan adoption and PID reuse outside owned lifetime | No new recovery or time limit | None | Explicit non-goal |

**TDD and budget.** Write the interrupted parent wait regression first. One fixture per additional uncovered class. A sourced wait double distinguishes interruption from reaping. A real delayed fake worker under smoke confirms liveness and output ordering. This does not certify kernel tracing. Keep `tests/smoke.sh:130–281,324–443,501–556` and L1 passing.

**Blast radius and audit.** Adopt the owner-local finish transition and adapter-specific waits. Draining may take longer than abandoning a live job. No new timeout, privilege, dependency or stream handling. No temporary seam. Dispatch this slice, common decisions and gates, L1's committed wait-to-running contract, the bounded L1 lifecycle diff, `nettotalizer:162–268,344–355,462–525,570–574,728–757` and the cited tests. Only the two existing worker hierarchies enter this context. Stop if reliable completion needs a new worker, escalation policy or control of the terminal.

## Alternatives and slice audit

| Do not do this | Reason | Revisit if |
|---|---|---|
| Forward before the FIFO write or only move traps past one callback | A killed reader can strand the writer. Other release branches retain the race. | none: rejected on merit |
| Enable job control, require Perl, or replace the signal reset | Changes terminal semantics or removes optional-dependency support. | The foreground or dependency contract changes. |
| Replace callbacks with a platform switch or introduce a state-machine framework | Moves adapter knowledge into the lifecycle or adds machinery without removing the ordering obligation. | A further adapter exposes repeated policy after L2. |
| Remove the startup sweep in isolation | Can miss the registration interval or lose abort-specific TERM. | Explicit ownership covers launch through registration and cancellation. |
| Split L1 by start result or L2 by platform | Smaller diffs would leave two release decisions or incomplete shutdown semantics under a shared trap policy. | none: rejected on merit |
| Merge L1 and L2 | A single phase model is attractive, but release and shutdown have independent failure oracles and can ship separately. | none: rejected on merit |

## Acceptance criteria

- [ ] L1 returns the child's deliberate status in both the measured and degraded release fixtures, with a single launch and no post-release shim cancellation.
- [ ] L2 preserves the command result, drains the selected adapter, and leaves no live fixture worker in the specified shutdown cases.

## Validation gates

Both slices retain the program guardrails. Lifecycle behavior is shipped behavior. Release authorization, phase guards and owned waits are required safety enforcement. Tests, fixtures and CI are verification aids. Plans, receipts and mirrors are process metadata. No maintained-aid exception. No durable state, schema, restart authority or new destructive consumer. The existing temporary files are per-invocation facts only. No untraced effects accepted.

For the current slice run `bash -n nettotalizer` and `task check` (smoke includes unit), then the repository's `task ci` certification and required `ci-required` job under the shared protocol. Stop evidence collection after the named representative cases and normal gates pass. No new mutation, platform matrix, timing race loop, hosted experiment or harness obligation. Native terminal behavior beyond the existing group checks is outside this evidence.

## Operating discipline

The shared REVIEW-LOOP and CONTRACT-CLOSURE protocols supplied by `$implement-architecture-slice` govern representation, artifacts, evidence limits, family closure, precise-root comparisons across review and verification, diagnosis before reruns, approach stops, review and verification, base updates, exact-head local certification, same-head post-ready CI, merge, journal and pointer-based tracking. Repository `Review-loop exception:` entries — none. Use shared DESIGN-COST for scoped re-audits. Each slice has one initial review and at most one ordinary replacement under that protocol. Stop on a representation mismatch or a change in owner, approved outcome or single-PR scope. Keep the current contract in this plan and receipts in the discussion.
