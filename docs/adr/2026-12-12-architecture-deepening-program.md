# NetTotalizer architecture deepening program — 2026-12-12

**NT26** · Accepted design · Implementation complete · [Vocabulary](../../GLOSSARY.md)

Preserve the behavior of the measured command first, then the honesty of the network summary, accuracy, overhead and simplicity, in that order. This index locates the current contracts. Each numbered slice in a linked plan is one intended pull request and one fresh context. The [program tracker (#28)](https://github.com/the-sarge/nettotalizer/issues/28) owns live issue numbers and completion state.

## Tracks and dependencies

| Track | Normative plan | Parent | Slices | Direct prerequisites | Initial state |
|---|---|---|---|---|---|
| L · Measured command lifecycle | [Release and shutdown](2026-12-12-command-lifecycle-plan.md) | [#19](https://github.com/the-sarge/nettotalizer/issues/19) | 2 | L1 → L2 | L1 ready |
| W · Interface measurement | [Valid readings and window](2026-12-12-interface-window-plan.md) | [#20](https://github.com/the-sarge/nettotalizer/issues/20) | 2 | W1 and L2 → W2 | W1 ready |
| R · Measurement validity | [Linux and macOS reporting](2026-12-12-measurement-validity-plan.md) | [#21](https://github.com/the-sarge/nettotalizer/issues/21) | 2 | W1 → R2 | R1 ready |

L1, L2, W1, W2, R1 and R2 are complete. No slices remain. Use isolated worktrees for independent slices. L2 consumes L1's common lifecycle transition. W2 needs both W1's finished estimate and L2's protected normal shutdown entry. R2 needs W1's distinction between a usable estimate and missing counters. R1 and R2 are independent. Prefer release, shutdown, window and reporting in that order when working serially. The arrows alone describe blockers.

After their prerequisites merge, L2 and R2 can overlap. W2 and R2 change nearby macOS orchestration. Coordinate those edits and integrate one at a time, preserving the other's tests. R1 can overlap either, subject to normal integration of edits to the shared executable and tests. Check the current tracker before assigning work.

## Outcomes closed without implementation

| Decision · do not do this | Reason | Revisit if |
|---|---|---|
| Replace Bash, split installation or add dependencies | A single copyable executable still supports these changes and the system Bash on macOS. | A demonstrated reliability requirement cannot be met within Bash 3.2. |
| Route BSD through delayed launch | Foreground snapshots require no process attachment. | BSD acquires a process measurement adapter requiring a stable PID. |
| Stream samples to a persistent reducer | A second worker adds pipe, flush and shutdown obligations without recovering missed processes. Closing the window earlier addresses cleanup traffic. | Representative commands show material storage or exit cost, long runs become central, or raw observation retention becomes unacceptable. |
| Add a performance gate or testing infrastructure project | Existing interfaces accept controlled fixtures. No performance objective calls for another gate. | A measured workload or a required behavior lacks an adequate test seam. |

The plans close the remaining alternatives within their tracks. Reassess after this program before any broader refactor.

## Rules that bind every track

Keep one executable, command identity, input including closed stdin, stdout, stderr, exit status, foreground group and current privileges. Only the Linux tracer may require sudo. Keep the shared three-line formatter and the documented exceptions specified in the plans. Assign each transition or reading to one owner. No persisted authority, schema migration, extra worker, or temporary duplicate owner is authorized. Each plan names the evidence and scope for its exceptions to previous behavior.

Use the shared review-loop and contract-closure protocols supplied by `$implement-architecture-slice`. No repository review-loop exceptions apply. After merge, record the dev-journal completion account and reconcile the child, dependencies, tracker and OmniFocus before completing the slice task. Plans hold the contracts. Review history belongs in the linked discussions.
