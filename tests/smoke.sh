#!/usr/bin/env bash
set -u

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)

fail() {
  echo "not ok - $*" >&2
  exit 1
}

ok() {
  echo "ok - $*"
}

assert_eq() {
  local expected=$1
  local actual=$2
  local label=$3

  if [ "$actual" != "$expected" ]; then
    fail "$label: expected '$expected', got '$actual'"
  fi
}

tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/nettotalizer-smoke.XXXXXX") ||
  fail "mktemp failed"
trap 'rm -rf "$tmpdir"' EXIT

cd "$repo_root" || fail "cd repo root failed"

bash -n ./nettotalizer || fail "bash syntax check failed"
ok "bash syntax"

bash "$script_dir/unit.sh" >"$tmpdir/unit.out" 2>&1 || {
  cat "$tmpdir/unit.out" >&2
  fail "unit tests failed"
}
ok "unit tests"

./nettotalizer --help >"$tmpdir/help.out" 2>&1
rc=$?
assert_eq 64 "$rc" "help exit code"
grep -q 'Usage: nettotalizer <command> \[args...\]' "$tmpdir/help.out" ||
  fail "help output missing usage"
ok "help output"

mkdir -p "$tmpdir/bin" || fail "mkdir failed"
cat >"$tmpdir/bin/uname" <<'EOF'
#!/usr/bin/env sh
printf '%s\n' "${NETTOTALIZER_FAKE_UNAME:-TestOS}"
EOF
chmod +x "$tmpdir/bin/uname" || fail "chmod fake uname failed"

cat >"$tmpdir/bin/id" <<'EOF'
#!/usr/bin/env sh
if [ "${1:-}" = "-u" ]; then
  printf '%s\n' "${NETTOTALIZER_FAKE_ID_U:-0}"
  exit 0
fi

exec /usr/bin/id "$@"
EOF
chmod +x "$tmpdir/bin/id" || fail "chmod fake id failed"

cat >"$tmpdir/bin/mkfifo" <<'EOF'
#!/usr/bin/env sh
if [ "${NETTOTALIZER_FAKE_MKFIFO_FAIL:-0}" = 1 ]; then
  exit 1
fi

if [ "${NETTOTALIZER_FAKE_GATE_OPEN_FAIL:-0}" = 1 ]; then
  exec ln -s "$1.missing/gate" "$1"
fi
PATH=/usr/bin:/bin:/usr/sbin:/sbin exec mkfifo "$@"
EOF
chmod +x "$tmpdir/bin/mkfifo" || fail "chmod fake mkfifo failed"

NETTOTALIZER_FAKE_UNAME=TestOS PATH="$tmpdir/bin:$PATH" ./nettotalizer bash -c 'exit 42' \
  >"$tmpdir/exit.out" 2>"$tmpdir/exit.err"
rc=$?
assert_eq 42 "$rc" "wrapped exit code"
grep -q 'unsupported platform TestOS' "$tmpdir/exit.err" ||
  fail "unsupported platform warning missing"
ok "wrapped exit code"

NETTOTALIZER_FAKE_UNAME=TestOS PATH="$tmpdir/bin:$PATH" ./nettotalizer sh -c 'printf "%s\n" hello' \
  >"$tmpdir/stdout.out" 2>"$tmpdir/stdout.err"
rc=$?
assert_eq 0 "$rc" "stdout preservation exit code"
assert_eq hello "$(cat "$tmpdir/stdout.out")" "stdout preservation"
ok "stdout preservation"

cat >"$tmpdir/bin/bpftrace" <<'EOF'
#!/usr/bin/env sh
case "${NETTOTALIZER_FAKE_BPFTRACE_MODE:-ready}" in
  ready)
    : >"${NETTOTALIZER_FAKE_READY_FILE:?}"
    printf 'NETTOTALIZER_READY\n'
    sleep 0.1
    printf 'NETTOTALIZER_RX 2048\n'
    printf 'NETTOTALIZER_TX 512\n'
    ;;
  silent-end|partial-end)
    printf 'NETTOTALIZER_READY\n'
    if [ "$NETTOTALIZER_FAKE_BPFTRACE_MODE" = partial-end ]; then
      printf 'NETTOTALIZER_RX 1536\n'
    fi
    # Stay alive through readiness like bpftrace -p (the fifth argument is the PID).
    while kill -0 "$5" 2>/dev/null; do
      sleep 0.05
    done
    ;;
  fail-before-ready)
    exit 7
    ;;
  slow-ready)
    printf '%s\n' "$$" >"${NETTOTALIZER_FAKE_TRACER_PID_FILE:?}"
    trap 'exit 0' INT TERM
    while :; do
      sleep 0.1
    done
    printf 'NETTOTALIZER_READY\n'
    ;;
  *)
    printf 'unexpected fake bpftrace mode: %s\n' "$NETTOTALIZER_FAKE_BPFTRACE_MODE" >&2
    exit 2
    ;;
esac
EOF
chmod +x "$tmpdir/bin/bpftrace" || fail "chmod fake bpftrace failed"

cat >"$tmpdir/bin/sudo" <<'EOF'
#!/usr/bin/env sh
if [ "${1:-}" = "-v" ]; then
  exit "${NETTOTALIZER_FAKE_SUDO_VALIDATE_STATUS:-0}"
fi

exec "$@"
EOF
chmod +x "$tmpdir/bin/sudo" || fail "chmod fake sudo failed"

ready_file="$tmpdir/bpftrace-ready"
NETTOTALIZER_FAKE_UNAME=Linux \
  NETTOTALIZER_FAKE_BPFTRACE_MODE=ready \
  NETTOTALIZER_FAKE_READY_FILE="$ready_file" \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'test -f "$1" || exit 66; printf "%s\n" linux-ready' sh "$ready_file" \
  >"$tmpdir/linux-ready.out" 2>"$tmpdir/linux-ready.err"
rc=$?
assert_eq 0 "$rc" "Linux ready-gated exit code"
assert_eq linux-ready "$(cat "$tmpdir/linux-ready.out")" "Linux ready-gated stdout"
tail -n 3 "$tmpdir/linux-ready.err" | grep -q '^total 2.5KB$' ||
  fail "Linux ready-gated total summary mismatch"
tail -n 3 "$tmpdir/linux-ready.err" | grep -q '^received 2.0KB$' ||
  fail "Linux ready-gated received summary mismatch"
tail -n 3 "$tmpdir/linux-ready.err" | grep -q '^sent 512B$' ||
  fail "Linux ready-gated sent summary mismatch"
ok "Linux command waits for tracer readiness"

NETTOTALIZER_FAKE_UNAME=Linux \
  NETTOTALIZER_FAKE_BPFTRACE_MODE=silent-end \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'echo silent-end' \
  >"$tmpdir/silent-end.out" 2>"$tmpdir/silent-end.err"
assert_eq 0 "$?" "Linux missing totals preserve exit code"
assert_eq silent-end "$(cat "$tmpdir/silent-end.out")" "Linux missing totals preserve stdout"
assert_eq "nettotalizer: bpftrace measurement failed" "$(cat "$tmpdir/silent-end.err")" "Linux missing totals warn without a summary"
ok "Linux missing totals after readiness"

NETTOTALIZER_FAKE_UNAME=Linux \
  NETTOTALIZER_FAKE_BPFTRACE_MODE=partial-end \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'echo partial-end; exit 42' \
  >"$tmpdir/partial-end.out" 2>"$tmpdir/partial-end.err"
assert_eq 42 "$?" "Linux partial totals preserve exit code"
assert_eq partial-end "$(cat "$tmpdir/partial-end.out")" "Linux partial totals preserve stdout"
assert_eq "nettotalizer: bpftrace TX unavailable, received 1536 bytes" "$(cat "$tmpdir/partial-end.err")" "Linux partial totals warn without a summary"
ok "Linux partial totals after readiness"

stdin_ready_file="$tmpdir/bpftrace-stdin-ready"
printf 'abc\n' | NETTOTALIZER_FAKE_UNAME=Linux \
  NETTOTALIZER_FAKE_BPFTRACE_MODE=ready \
  NETTOTALIZER_FAKE_READY_FILE="$stdin_ready_file" \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer cat >"$tmpdir/linux-stdin.out" 2>"$tmpdir/linux-stdin.err"
rc=$?
assert_eq 0 "$rc" "Linux measured stdin exit code"
assert_eq abc "$(cat "$tmpdir/linux-stdin.out")" "Linux measured stdin"
tail -n 3 "$tmpdir/linux-stdin.err" | grep -q '^total 2.5KB$' ||
  fail "Linux measured stdin total summary mismatch"
tail -n 3 "$tmpdir/linux-stdin.err" | grep -q '^received 2.0KB$' ||
  fail "Linux measured stdin received summary mismatch"
tail -n 3 "$tmpdir/linux-stdin.err" | grep -q '^sent 512B$' ||
  fail "Linux measured stdin sent summary mismatch"
ok "Linux measured command preserves piped stdin"

closed_stdin_ready_file="$tmpdir/bpftrace-closed-stdin-ready"
NETTOTALIZER_FAKE_UNAME=Linux \
  NETTOTALIZER_FAKE_BPFTRACE_MODE=ready \
  NETTOTALIZER_FAKE_READY_FILE="$closed_stdin_ready_file" \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s" closed-ok; exit 23' \
  <&- >"$tmpdir/linux-closed-stdin.out" 2>"$tmpdir/linux-closed-stdin.err"
rc=$?
assert_eq 23 "$rc" "Linux measured closed stdin exit code"
assert_eq closed-ok "$(cat "$tmpdir/linux-closed-stdin.out")" \
  "Linux measured closed stdin stdout"
if grep -q 'Bad file descriptor' "$tmpdir/linux-closed-stdin.err"; then
  fail "Linux measured closed stdin emitted fd diagnostics"
fi
ok "Linux measured command tolerates closed stdin"

sudo_leak_tmpdir="$tmpdir/sudo-leak-tmp"
mkdir -p "$sudo_leak_tmpdir" || fail "mkdir sudo leak tmpdir failed"
NETTOTALIZER_FAKE_UNAME=Linux \
  NETTOTALIZER_FAKE_ID_U=501 \
  NETTOTALIZER_FAKE_SUDO_VALIDATE_STATUS=1 \
  TMPDIR="$sudo_leak_tmpdir" \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s" sudo-fallback; exit 17' \
  >"$tmpdir/linux-sudo-fallback.out" 2>"$tmpdir/linux-sudo-fallback.err"
rc=$?
assert_eq 17 "$rc" "Linux sudo fallback exit code"
assert_eq sudo-fallback "$(cat "$tmpdir/linux-sudo-fallback.out")" \
  "Linux sudo fallback stdout"
grep -q 'sudo authentication failed; running unmeasured' \
  "$tmpdir/linux-sudo-fallback.err" ||
  fail "Linux sudo fallback warning missing"
if find "$sudo_leak_tmpdir" -name 'nettotalizer.*' -print -quit | grep -q .; then
  fail "Linux sudo fallback leaked bpftrace temp files"
fi
ok "Linux sudo fallback cleans up tracer temp file"

NETTOTALIZER_FAKE_UNAME=Linux \
  NETTOTALIZER_FAKE_BPFTRACE_MODE=fail-before-ready \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s\n" linux-unmeasured; exit 42' \
  >"$tmpdir/linux-fail.out" 2>"$tmpdir/linux-fail.err"
rc=$?
assert_eq 42 "$rc" "Linux failed tracer preserves exit code"
assert_eq linux-unmeasured "$(cat "$tmpdir/linux-fail.out")" "Linux failed tracer stdout"
grep -q 'bpftrace exited before command start; running unmeasured' "$tmpdir/linux-fail.err" ||
  fail "Linux failed tracer warning missing"
if tail -n 3 "$tmpdir/linux-fail.err" | grep -Eq '^(total|received|sent) '; then
  fail "Linux failed tracer should not print a measured summary"
fi
ok "Linux tracer failure runs unmeasured"

assert_pre_ready_signal_cleanup() {
  local signal=$1
  local expected_status=$2
  local tracer_pid_file wrapper_pid children rc pid timeout_file watchdog_pid

  tracer_pid_file="$tmpdir/slow-tracer-$signal.pid"
  timeout_file="$tmpdir/slow-wrapper-$signal.timeout"
  rm -f "$tracer_pid_file"
  rm -f "$timeout_file"

  command -v perl >/dev/null 2>&1 ||
    fail "perl not found for signal-disposition smoke helper"

  # Bash starts background jobs with SIGINT ignored. Reset it before execing the
  # wrapper so this probe exercises nettotalizer's INT trap.
  NETTOTALIZER_FAKE_UNAME=Linux \
    NETTOTALIZER_FAKE_BPFTRACE_MODE=slow-ready \
    NETTOTALIZER_FAKE_TRACER_PID_FILE="$tracer_pid_file" \
    PATH="$tmpdir/bin:$PATH" \
    perl -e '$SIG{INT} = "DEFAULT"; $SIG{TERM} = "DEFAULT"; exec @ARGV; die "exec failed: $!\n"' \
      ./nettotalizer sh -c 'sleep 30' \
    >"$tmpdir/linux-$signal.out" 2>"$tmpdir/linux-$signal.err" &
  wrapper_pid=$!

  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ -s "$tracer_pid_file" ] && break
    sleep 0.1
  done
  [ -s "$tracer_pid_file" ] || fail "slow tracer did not start for $signal"

  children=
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    children=$(pgrep -P "$wrapper_pid" 2>/dev/null || true)
    [ "$(printf '%s\n' "$children" | sed '/^$/d' | wc -l | tr -d ' ')" -ge 2 ] && break
    sleep 0.1
  done

  kill "-$signal" "$wrapper_pid" 2>/dev/null || true
  (
    sleep 5
    if kill -0 "$wrapper_pid" 2>/dev/null; then
      : >"$timeout_file"
      kill -TERM "$wrapper_pid" 2>/dev/null || true
      sleep 0.5
      kill -KILL "$wrapper_pid" 2>/dev/null || true
    fi
  ) &
  watchdog_pid=$!
  wait "$wrapper_pid"
  rc=$?
  kill "$watchdog_pid" 2>/dev/null || true
  wait "$watchdog_pid" 2>/dev/null || true
  [ ! -e "$timeout_file" ] || fail "pre-ready $signal wrapper did not exit"
  assert_eq "$expected_status" "$rc" "pre-ready $signal exit code"

  for pid in $children "$(cat "$tracer_pid_file")"; do
    if kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" 2>/dev/null || true
      fail "pre-ready $signal leaked process $pid"
    fi
  done
  ok "Linux pre-ready $signal cleans up tracer and gated command"
}

assert_pre_ready_signal_cleanup INT 130
assert_pre_ready_signal_cleanup TERM 143

cat >"$tmpdir/bin/nettop" <<'EOF'
#!/usr/bin/env sh
case "${NETTOTALIZER_FAKE_NETTOP_MODE:-ready}" in
  fail)
    exit 5
    ;;
  ready)
    printf ',bytes_in,bytes_out,\n'
    printf 'bash.%s,0,0,\n' "$$"
    ;;
  observed)
    printf ',bytes_in,bytes_out,\n'
    printf '%s\n' "${NETTOTALIZER_ROWS:-command.42,123,45,}"
    if [ -e "$NETTOTALIZER_SAMPLE.ready" ]; then
      : >"$NETTOTALIZER_SAMPLE"
    else
      : >"$NETTOTALIZER_SAMPLE.ready"
    fi
    ;;
  pre-release-row-then-empty)
    count_file=${NETTOTALIZER_FAKE_NETTOP_COUNT_FILE:?}
    count=$(cat "$count_file" 2>/dev/null || printf '0')
    count=$((count + 1))
    printf '%s\n' "$count" >"$count_file"
    printf ',bytes_in,bytes_out,\n'
    if [ "$count" -eq 1 ]; then
      printf 'bash.%s,0,0,\n' "$$"
    fi
    ;;
  ready-after-pre-release-traffic)
    : >"${NETTOTALIZER_FAKE_PRE_READY_TRAFFIC_FILE:?}"
    printf ',bytes_in,bytes_out,\n'
    printf 'bash.%s,0,0,\n' "$$"
    ;;
  slow-ready)
    printf '%s\n' "$$" >"${NETTOTALIZER_FAKE_NETTOP_PID_FILE:?}"
    trap 'exit 0' HUP INT TERM
    while :; do
      sleep 0.1
    done
    ;;
  *)
    printf 'unexpected fake nettop mode: %s\n' "$NETTOTALIZER_FAKE_NETTOP_MODE" >&2
    exit 2
    ;;
esac
EOF
chmod +x "$tmpdir/bin/nettop" || fail "chmod fake nettop failed"

assert_macos_pre_ready_signal_cleanup() {
  local signal=$1
  local expected_status=$2
  local nettop_pid_file wrapper_pid rc timeout_file watchdog_pid pid

  nettop_pid_file="$tmpdir/slow-nettop-$signal.pid"
  timeout_file="$tmpdir/slow-macos-wrapper-$signal.timeout"
  rm -f "$nettop_pid_file"
  rm -f "$timeout_file"

  command -v perl >/dev/null 2>&1 ||
    fail "perl not found for signal-disposition smoke helper"

  # Bash starts background jobs with SIGINT ignored. Reset it before execing the
  # wrapper so this probe exercises nettotalizer's INT trap.
  NETTOTALIZER_FAKE_UNAME=Darwin \
    NETTOTALIZER_FAKE_NETTOP_MODE=slow-ready \
    NETTOTALIZER_FAKE_NETTOP_PID_FILE="$nettop_pid_file" \
    PATH="$tmpdir/bin:$PATH" \
    perl -e '$SIG{INT} = "DEFAULT"; $SIG{TERM} = "DEFAULT"; exec @ARGV; die "exec failed: $!\n"' \
      ./nettotalizer sh -c 'sleep 30' \
    >"$tmpdir/macos-$signal.out" 2>"$tmpdir/macos-$signal.err" &
  wrapper_pid=$!

  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ -s "$nettop_pid_file" ] && break
    sleep 0.1
  done
  [ -s "$nettop_pid_file" ] || fail "slow nettop did not start for $signal"

  kill "-$signal" "$wrapper_pid" 2>/dev/null || true
  (
    sleep 5
    if kill -0 "$wrapper_pid" 2>/dev/null; then
      : >"$timeout_file"
      kill -TERM "$wrapper_pid" 2>/dev/null || true
      sleep 0.5
      kill -KILL "$wrapper_pid" 2>/dev/null || true
    fi
  ) &
  watchdog_pid=$!
  wait "$wrapper_pid"
  rc=$?
  kill "$watchdog_pid" 2>/dev/null || true
  wait "$watchdog_pid" 2>/dev/null || true
  [ ! -e "$timeout_file" ] || fail "macOS pre-ready $signal wrapper did not exit"
  assert_eq "$expected_status" "$rc" "macOS pre-ready $signal exit code"

  pid=$(cat "$nettop_pid_file")
  if kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    fail "macOS pre-ready $signal leaked nettop process $pid"
  fi

  ok "macOS pre-ready $signal cleans up active nettop"
}

assert_macos_pre_ready_signal_cleanup INT 130
assert_macos_pre_ready_signal_cleanup TERM 143

# A measured child that traps the forwarded signal and exits deliberately must
# have its real exit code preserved, not replaced by 130/143. This is an
# end-to-end contract guard; unit.sh force-injects the interrupted-wait race.
assert_measured_signal_preserves_exit_code() {
  local signal=$1
  local expected=$2
  local ready_file wrapper_pid rc timeout_file watchdog_pid

  ready_file="$tmpdir/measured-$signal.ready"
  timeout_file="$tmpdir/measured-$signal.timeout"
  rm -f "$ready_file" "$timeout_file"

  command -v perl >/dev/null 2>&1 ||
    fail "perl not found for measured signal helper"

  # Bash starts background jobs with SIGINT ignored. Reset it before execing the
  # wrapper so this probe exercises nettotalizer's post-release forward trap.
  NETTOTALIZER_FAKE_UNAME=Darwin \
    NETTOTALIZER_FAKE_NETTOP_MODE=ready \
    PATH="$tmpdir/bin:$PATH" \
    perl -e '$SIG{INT} = "DEFAULT"; $SIG{TERM} = "DEFAULT"; exec @ARGV; die "exec failed: $!\n"' \
      ./nettotalizer sh -c 'trap "exit $2" '"$signal"'; printf r >"$1"; while :; do sleep 0.1; done' sh "$ready_file" "$expected" \
    >"$tmpdir/measured-$signal.out" 2>"$tmpdir/measured-$signal.err" &
  wrapper_pid=$!

  # The child writes the ready file only after the wrapper has released it; the
  # poll-and-signal delay then targets the post-release forwarding path (the
  # wrapper is already forwarding during gate cleanup).
  for _ in $(seq 1 50); do
    [ -s "$ready_file" ] && break
    sleep 0.1
  done
  [ -s "$ready_file" ] || fail "measured child did not start for $signal"

  kill "-$signal" "$wrapper_pid" 2>/dev/null || true
  (
    sleep 5
    if kill -0 "$wrapper_pid" 2>/dev/null; then
      : >"$timeout_file"
      kill -KILL "$wrapper_pid" 2>/dev/null || true
    fi
  ) &
  watchdog_pid=$!
  wait "$wrapper_pid"
  rc=$?
  kill "$watchdog_pid" 2>/dev/null || true
  wait "$watchdog_pid" 2>/dev/null || true

  [ ! -e "$timeout_file" ] || fail "measured $signal wrapper did not exit"
  assert_eq "$expected" "$rc" "measured $signal preserves deliberate child exit code"
  ok "measured $signal preserves child exit code"
}

assert_measured_signal_preserves_exit_code TERM 42

# Regression for #13: a forwarded SIGINT must reach the measured command. With
# the bug, async-job INT is SIG_IGN and survives exec, so the child loops
# forever and the helper's 5s watchdog fires (timeout -> fail). A distinct exit
# code (47, not 130 and not TERM's 42) proves it is the child's deliberate code.
assert_measured_signal_preserves_exit_code INT 47

# Root-cause guard for #13: the SIGINT fix must NOT place the measured command in
# its own process group. A separate group (e.g. from `set -m`) makes a measured
# command that reads the controlling terminal stop on SIGTTIN and hang. The
# measured command must share the wrapper's group, so it is not a group leader:
# its own PID must differ from its process-group id.
NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_NETTOP_MODE=ready \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s %s\n" "$$" "$(ps -o pgid= -p $$ | tr -d " ")"' \
  >"$tmpdir/measured-pgid.out" 2>"$tmpdir/measured-pgid.err"
rc=$?
assert_eq 0 "$rc" "measured process-group probe exit code"
measured_pid=$(awk 'NR==1{print $1}' "$tmpdir/measured-pgid.out")
measured_pgid=$(awk 'NR==1{print $2}' "$tmpdir/measured-pgid.out")
if [ -z "$measured_pid" ] || [ -z "$measured_pgid" ]; then
  fail "measured process-group probe produced no PID/PGID output"
fi
if [ "$measured_pid" = "$measured_pgid" ]; then
  fail "measured command is its own process-group leader (PID=$measured_pid PGID=$measured_pgid); a separate group breaks terminal reads via SIGTTIN"
fi
ok "measured command shares the wrapper process group (no SIGTTIN regression)"

# #13 soft-dependency contract: without perl the measured command must still run
# and be measured (only the SIGINT reset is skipped) -- it must NOT fall back to
# unmeasured. (An earlier set -m-based attempt regressed this, going unmeasured
# when perl was absent.) Build a PATH resolving every tool EXCEPT perl, then
# assert the command runs measured with its exit code preserved.
noperl_bin="$tmpdir/noperl-bin"
mkdir -p "$noperl_bin" || fail "mkdir noperl-bin failed"
for d in /bin /usr/bin /usr/local/bin /opt/homebrew/bin /sbin /usr/sbin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    [ -e "$f" ] || continue
    b=${f##*/}
    [ "$b" = perl ] && continue
    [ -e "$noperl_bin/$b" ] || ln -s "$f" "$noperl_bin/$b" 2>/dev/null
  done
done
if PATH="$tmpdir/bin:$noperl_bin" command -v perl >/dev/null 2>&1; then
  fail "no-perl smoke setup still resolves perl on PATH"
fi
NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_NETTOP_MODE=ready \
  PATH="$tmpdir/bin:$noperl_bin" \
  ./nettotalizer sh -c 'printf "%s\n" no-perl-measured; exit 23' \
  >"$tmpdir/noperl.out" 2>"$tmpdir/noperl.err"
rc=$?
assert_eq 23 "$rc" "measured command preserves exit code without perl"
assert_eq no-perl-measured "$(cat "$tmpdir/noperl.out")" "measured stdout without perl"
if grep -q 'running unmeasured' "$tmpdir/noperl.err"; then
  fail "measured command fell back to unmeasured without perl"
fi
grep -Eq '^(total|received|sent) ' "$tmpdir/noperl.err" ||
  fail "measurement summary missing without perl"
ok "measured command runs measured without perl (soft dependency)"

stuck_nettop_pid_file="$tmpdir/stuck-nettop-timeout.pid"
stuck_timeout_file="$tmpdir/stuck-nettop-timeout.timeout"
rm -f "$stuck_nettop_pid_file"
rm -f "$stuck_timeout_file"
NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_NETTOP_MODE=slow-ready \
  NETTOTALIZER_FAKE_NETTOP_PID_FILE="$stuck_nettop_pid_file" \
  NETTOTALIZER_TEST_READY_POLLS=3 \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s\n" macos-timeout-done; exit 29' \
  >"$tmpdir/macos-timeout.out" 2>"$tmpdir/macos-timeout.err" &
stuck_wrapper_pid=$!
(
  sleep 5
  if kill -0 "$stuck_wrapper_pid" 2>/dev/null; then
    : >"$stuck_timeout_file"
    kill -TERM "$stuck_wrapper_pid" 2>/dev/null || true
    sleep 0.5
    kill -KILL "$stuck_wrapper_pid" 2>/dev/null || true
  fi
) &
stuck_watchdog_pid=$!
wait "$stuck_wrapper_pid"
rc=$?
kill "$stuck_watchdog_pid" 2>/dev/null || true
wait "$stuck_watchdog_pid" 2>/dev/null || true
[ ! -e "$stuck_timeout_file" ] || fail "macOS readiness timeout wrapper did not exit"
assert_eq 29 "$rc" "macOS readiness timeout preserves exit code"
assert_eq macos-timeout-done "$(cat "$tmpdir/macos-timeout.out")" \
  "macOS readiness timeout stdout"
grep -q 'macOS sampler did not become ready before command start; measurement may undercount' \
  "$tmpdir/macos-timeout.err" ||
  fail "macOS readiness timeout warning missing"
if [ -s "$stuck_nettop_pid_file" ]; then
  stuck_nettop_pid=$(cat "$stuck_nettop_pid_file")
  if kill -0 "$stuck_nettop_pid" 2>/dev/null; then
    kill -TERM "$stuck_nettop_pid" 2>/dev/null || true
    fail "macOS readiness timeout leaked nettop process $stuck_nettop_pid"
  fi
fi
ok "macOS readiness timeout stops stuck sampler"

NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_NETTOP_MODE=fail \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s\n" macos-unmeasured; exit 37' \
  >"$tmpdir/macos-fail.out" 2>"$tmpdir/macos-fail.err"
rc=$?
assert_eq 37 "$rc" "macOS failed sampler preserves exit code"
assert_eq macos-unmeasured "$(cat "$tmpdir/macos-fail.out")" "macOS failed sampler stdout"
grep -q 'macOS sampler exited before command start; running unmeasured' "$tmpdir/macos-fail.err" ||
  fail "macOS failed sampler warning missing"
if tail -n 3 "$tmpdir/macos-fail.err" | grep -Eq '^(total|received|sent) '; then
  fail "macOS failed sampler should not print a measured summary"
fi
ok "macOS sampler failure runs unmeasured"

leak_tmpdir="$tmpdir/leak-tmp"
mkdir -p "$leak_tmpdir" || fail "mkdir leak tmpdir failed"
NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_MKFIFO_FAIL=1 \
  TMPDIR="$leak_tmpdir" \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s\n" fifo-fallback; exit 33' \
  >"$tmpdir/fifo-fallback.out" 2>"$tmpdir/fifo-fallback.err"
rc=$?
assert_eq 33 "$rc" "mkfifo fallback preserves exit code"
assert_eq fifo-fallback "$(cat "$tmpdir/fifo-fallback.out")" "mkfifo fallback stdout"
grep -q 'mkfifo failed; running unmeasured' "$tmpdir/fifo-fallback.err" ||
  fail "mkfifo fallback warning missing"
if tail -n 3 "$tmpdir/fifo-fallback.err" | grep -Eq '^(total|received|sent) '; then
  fail "mkfifo fallback should not print a measured summary"
fi
if find "$leak_tmpdir" -name 'nettotalizer.*' -print -quit | grep -q .; then
  fail "mkfifo fallback leaked nettotalizer temp files"
fi
ok "lifecycle init fallback cleans up temp files"

# A same-named shell helper must not shadow the requested executable.
ln -s /bin/sh "$tmpdir/bin/close_command_gate" || fail "create fallback command"
POSIXLY_CORRECT=1 NETTOTALIZER_FAKE_UNAME=Darwin NETTOTALIZER_FAKE_GATE_OPEN_FAIL=1 \
  TMPDIR="$leak_tmpdir" PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer close_command_gate -c 'echo launch; exit 34' \
  >"$tmpdir/open.out" 2>"$tmpdir/open.err"
assert_eq 34 "$?" "gate open fallback exit code"
assert_eq launch "$(cat "$tmpdir/open.out")" "gate open fallback runs once"
grep -q 'gate open failed; running unmeasured' "$tmpdir/open.err" ||
  fail "missing gate open warning"
if find "$leak_tmpdir" -name 'nettotalizer.*' -print -quit | grep -q .; then
  fail "gate open fallback leaked temporary files"
fi
ok "gate open fallback runs once and cleans up"

bash "$script_dir/release.sh" "$tmpdir/registering" registering 2>"$tmpdir/registering.err"
assert_eq 143 "$?" "TERM during shim registration"
if kill -0 "$(cat "$tmpdir/registering/pid")" 2>/dev/null; then
  fail "TERM during registration left the waiting shim alive"
fi
ok "command release registration cancellation"

for platform in macos linux registration; do
  bash "$script_dir/shutdown.sh" "$tmpdir/drain-$platform" "$platform" ||
    fail "$platform interrupted adapter shutdown"
  ok "$platform interrupted adapter shutdown"
done

for mode in ready timeout failure died writing read gone lost rejected; do
  bash "$script_dir/release.sh" "$tmpdir/release-$mode" "$mode" 2>"$tmpdir/release.err" || {
    cat "$tmpdir/release.err" >&2
    fail "command release $mode"
  }
  case "$mode" in
    timeout) grep -q timeout "$tmpdir/release.err" || fail "missing timeout warning" ;;
    failure|died) grep -q 'failed; running unmeasured' "$tmpdir/release.err" || fail "missing start warning" ;;
    rejected) grep -q 'gate write failed' "$tmpdir/release.err" || fail "missing gate write warning" ;;
  esac
  ok "command release $mode"
done


cat >"$tmpdir/bin/route" <<'EOF'
#!/usr/bin/env sh
case "$*" in
  "-n get default")
    printf '   interface: %s\n' "${NETTOTALIZER_FAKE_ROUTE_IFACE:-em0}"
    ;;
  *)
    exit 1
    ;;
esac
EOF
chmod +x "$tmpdir/bin/route" || fail "chmod fake route failed"

cat >"$tmpdir/bin/netstat" <<'EOF'
#!/usr/bin/env sh
if [ -e "${NETTOTALIZER_FAKE_PRE_READY_TRAFFIC_FILE:?}" ]; then
  rx=201000
  tx=302000
else
  rx=1000
  tx=2000
fi

cat <<NETSTAT
Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll
em0 1500 <Link#1> 00:11:22:33:44:55 10 0 $rx 20 0 $tx 0
NETSTAT
EOF
chmod +x "$tmpdir/bin/netstat" || fail "chmod fake macOS netstat failed"

pre_release_sample_count="$tmpdir/macos-pre-release-sample-count"
no_pre_ready_traffic_file="$tmpdir/macos-no-pre-ready-traffic"
rm -f "$pre_release_sample_count"
rm -f "$no_pre_ready_traffic_file"
NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_NETTOP_MODE=pre-release-row-then-empty \
  NETTOTALIZER_FAKE_NETTOP_COUNT_FILE="$pre_release_sample_count" \
  NETTOTALIZER_FAKE_PRE_READY_TRAFFIC_FILE="$no_pre_ready_traffic_file" \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s\n" macos-fast-no-sample' \
  >"$tmpdir/macos-fast-no-sample.out" 2>"$tmpdir/macos-fast-no-sample.err"
rc=$?
assert_eq 0 "$rc" "macOS fast no-sample exit code"
assert_eq macos-fast-no-sample "$(cat "$tmpdir/macos-fast-no-sample.out")" \
  "macOS fast no-sample stdout"
[ -s "$pre_release_sample_count" ] ||
  fail "macOS fake sampler did not emit pre-release row"
grep -q 'no samples captured (process tree finished between nettop polls)' \
  "$tmpdir/macos-fast-no-sample.err" ||
  fail "macOS fast no-sample warning missing"
tail -n 3 "$tmpdir/macos-fast-no-sample.err" | grep -q '^total 0B$' ||
  fail "macOS fast no-sample total summary mismatch"
tail -n 3 "$tmpdir/macos-fast-no-sample.err" | grep -q '^received 0B$' ||
  fail "macOS fast no-sample received summary mismatch"
tail -n 3 "$tmpdir/macos-fast-no-sample.err" | grep -q '^sent 0B$' ||
  fail "macOS fast no-sample sent summary mismatch"
ok "macOS pre-release samples do not suppress no-sample warning"

pre_ready_traffic_file="$tmpdir/macos-pre-ready-traffic"
rm -f "$pre_ready_traffic_file"
NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_NETTOP_MODE=ready-after-pre-release-traffic \
  NETTOTALIZER_FAKE_PRE_READY_TRAFFIC_FILE="$pre_ready_traffic_file" \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s\n" macos-no-network' \
  >"$tmpdir/macos-pre-ready.out" 2>"$tmpdir/macos-pre-ready.err"
rc=$?
assert_eq 0 "$rc" "macOS pre-ready interface traffic exit code"
assert_eq macos-no-network "$(cat "$tmpdir/macos-pre-ready.out")" \
  "macOS pre-ready interface traffic stdout"
[ -e "$pre_ready_traffic_file" ] ||
  fail "macOS fake sampler did not simulate pre-release interface traffic"
if grep -q 'interface delta estimate' "$tmpdir/macos-pre-ready.err"; then
  fail "macOS fallback included pre-release interface traffic"
fi
tail -n 3 "$tmpdir/macos-pre-ready.err" | grep -q '^total 0B$' ||
  fail "macOS pre-ready interface traffic total summary mismatch"
tail -n 3 "$tmpdir/macos-pre-ready.err" | grep -q '^received 0B$' ||
  fail "macOS pre-ready interface traffic received summary mismatch"
tail -n 3 "$tmpdir/macos-pre-ready.err" | grep -q '^sent 0B$' ||
  fail "macOS pre-ready interface traffic sent summary mismatch"
ok "macOS fallback ignores pre-release interface traffic"

cat >"$tmpdir/bin/netstat" <<'EOF'
#!/usr/bin/env sh
case "$NETTOTALIZER_FAKE_UNAME:$*" in
  "Darwin:-ibn"|"FreeBSD:-ibn -I em0") ;;
  *) exit 1 ;;
esac
echo 'Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll'
if [ ! -e "$NETTOTALIZER_SAMPLE.start" ]; then
  : >"$NETTOTALIZER_SAMPLE.start"
  [ "$reading" = missing ] && exit 0
  rx=0 tx=2000
else
  rx=131072 tx=6096
  case "$reading" in
    cleanup|command)
      echo close >>"$NETTOTALIZER_SAMPLE.events"
      if [ ! -e "$NETTOTALIZER_SAMPLE.traffic" ]; then
        rx=0 tx=2000
      fi
      ;;
    reset) tx=100 ;;
    malformed) rx=- ;;
  esac
fi
echo "em0 1500 <Link#1> 00:11:22:33:44:55 10 0 $rx 20 0 $tx 0"
if [ "$reading" = failed ] && [ "$rx" = 131072 ]; then exit 1; fi
EOF
chmod +x "$tmpdir/bin/netstat" || fail "chmod fake netstat failed"

# A measured executable can share a name with a shell helper.
cat >"$tmpdir/bin/read_interface" <<'EOF'
#!/usr/bin/env sh
if [ "$NETTOTALIZER_FAKE_UNAME" = Darwin ]; then
  tries=0
  until [ -e "$NETTOTALIZER_SAMPLE" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 200 ] || exit 1
    sleep 0.01
  done
fi
case "$reading" in
  cleanup|command)
    [ "$reading" = command ] && : >"$NETTOTALIZER_SAMPLE.traffic"
    echo command >>"$NETTOTALIZER_SAMPLE.events"
    ;;
esac
printf '%s' "$iface_platform"
exit 19
EOF
chmod +x "$tmpdir/bin/read_interface" || fail "chmod measured command failed"

# Inject the same interface traffic either in the command or at sampler TERM.
for timing in cleanup command; do
  sample="$tmpdir/window-$timing"
  NETTOTALIZER_FAKE_UNAME=Darwin NETTOTALIZER_FAKE_NETTOP_MODE=observed \
    NETTOTALIZER_SAMPLE="$sample" reading="$timing" PATH="$tmpdir/bin:$PATH" \
    iface_platform=client_mode bash -c '
      kill() {
        if [ "$1" = -TERM ] && [ "$2" = "${sampler_pid:-}" ]; then
          echo cleanup >>"$NETTOTALIZER_SAMPLE.events"
          : >"$NETTOTALIZER_SAMPLE.traffic"
        fi
        builtin kill "$@"
      }
      awk() {
        [ "$1" = -F, ] && echo reduce >>"$NETTOTALIZER_SAMPLE.events"
        command awk "$@"
      }
      export -f kill awk
      exec ./nettotalizer read_interface
    ' >"$sample.out" 2>"$sample.err"
  assert_eq 19 "$?" "macOS $timing traffic status"
  assert_eq 'command
close
cleanup
reduce' "$(cat "$sample.events")" "macOS $timing traffic order"
  if [ "$timing" = cleanup ]; then
    assert_eq 'total 168B
received 123B
sent 45B' "$(cat "$sample.err")" "macOS ignores cleanup traffic"
  else
    grep -q 'interface delta estimate' "$sample.err" || fail "missing in-window warning"
    assert_eq 'total 132.0KB
received 128.0KB
sent 4.0KB' "$(tail -n 3 "$sample.err")" "macOS counts in-window traffic"
  fi
  ok "macOS $timing traffic"
done

# Reject release after the baseline succeeds. No command ran to measure.
sample="$tmpdir/window-abort"
NETTOTALIZER_FAKE_UNAME=Darwin NETTOTALIZER_FAKE_NETTOP_MODE=observed \
  NETTOTALIZER_SAMPLE="$sample" reading=cleanup PATH="$tmpdir/bin:$PATH" \
  bash -c '
    printf() {
      [ "$1" = "\n" ] && return 1
      builtin printf "$@"
    }
    export -f printf
    exec ./nettotalizer touch "$NETTOTALIZER_SAMPLE.ran"
  ' 2>"$sample.err"
grep -q 'command gate write failed' "$sample.err" || fail "release was not rejected"
[ -e "$sample.start" ] && [ ! -e "$sample.ran" ] && [ ! -e "$sample.events" ] ||
  fail "macOS abort should take only the baseline"
ok "macOS abort skips closing read"

for reading in missing zero reset malformed failed; do
  for os in Darwin FreeBSD; do
    NETTOTALIZER_FAKE_UNAME=$os NETTOTALIZER_FAKE_NETTOP_MODE=observed \
      NETTOTALIZER_SAMPLE="$tmpdir/$os-$reading" reading=$reading PATH="$tmpdir/bin:$PATH" \
      iface_platform=client_mode ./nettotalizer read_interface >"$tmpdir/result.out" 2>"$tmpdir/result.err"
    assert_eq 19 "$?" "$os $reading status"
    assert_eq client_mode "$(cat "$tmpdir/result.out")" "$os $reading stdout"
    err="$tmpdir/result.err"
    if [ "$reading" = zero ]; then
      grep -q '^received 128.0KB$' "$err" || fail "$os ignored zero baseline"
    elif [ "$os" = Darwin ]; then
      grep -q '^received 123B$' "$err" && grep -q '^sent 45B$' "$err" ||
        fail "macOS $reading replaced process counts"
    else
      case "$reading" in
        missing) warning='running unmeasured' ;;
        reset) warning='received 131072 bytes' ;;
        malformed) warning='sent 4096 bytes' ;;
        failed) warning='incomplete em0 interface delta estimate' ;;
      esac
      grep -q "$warning" "$err" || fail "BSD $reading warning"
      if grep -Eq '^(total|received|sent) ' "$err"; then
        fail "BSD $reading printed a summary"
      fi
    fi
    ok "$os $reading interface reading"
  done
done

err="$tmpdir/result.err"
check_macos_samples() {
  NETTOTALIZER_FAKE_UNAME=Darwin NETTOTALIZER_FAKE_NETTOP_MODE=observed \
    NETTOTALIZER_SAMPLE="$tmpdir/$1" NETTOTALIZER_ROWS="$2" reading="$3" \
    PATH="$tmpdir/bin:$PATH" iface_platform=client_mode ./nettotalizer read_interface \
    >"$tmpdir/result.out" 2>"$err"
  assert_eq 19 "$?" "macOS $1 status"
  assert_eq client_mode "$(cat "$tmpdir/result.out")" "macOS $1 stdout"
}

check_macos_samples damaged 'command.42,100000,' missing
assert_eq 'nettotalizer: nettop measurement unavailable, received 100000 bytes' \
  "$(cat "$err")" "macOS damaged samples give only directional evidence"

check_macos_samples mixed 'command.42,123,45,
child.43,999bad,50,' missing
assert_eq 'nettotalizer: incomplete nettop coverage, using complete samples only
total 168B
received 123B
sent 45B' "$(cat "$err")" "macOS mixed samples warn before complete counts"

check_macos_samples estimate 'command.42,100000,' zero
assert_eq 'nettotalizer: process samples may undercount received bytes; using em0 interface delta estimate that can include unrelated traffic
total 132.0KB
received 128.0KB
sent 4.0KB' "$(cat "$err")" "macOS estimate takes precedence over damaged samples"
ok "macOS distinguishes damaged and mixed samples and selects an eligible estimate"

cat >"$tmpdir/bin/netstat" <<EOF
#!/usr/bin/env sh
state='$tmpdir/macos-utun-netstat-state'
count=\$(cat "\$state" 2>/dev/null || printf '0')
count=\$((count + 1))
printf '%s\n' "\$count" >"\$state"

if [ "\$count" -eq 1 ]; then
  rx=1000
  tx=2000
else
  rx=132072
  tx=6096
fi

cat <<NETSTAT
Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll
utun0 1380 <Link#23> 10 0 \$rx 20 0 \$tx 0
NETSTAT
EOF
chmod +x "$tmpdir/bin/netstat" || fail "chmod fake macOS utun netstat failed"

rm -f "$tmpdir/macos-utun-netstat-state"
NETTOTALIZER_FAKE_UNAME=Darwin \
  NETTOTALIZER_FAKE_ROUTE_IFACE=utun0 \
  NETTOTALIZER_FAKE_NETTOP_MODE=ready \
  PATH="$tmpdir/bin:$PATH" \
  ./nettotalizer sh -c 'printf "%s\n" macos-utun-fallback' \
  >"$tmpdir/macos-utun.out" 2>"$tmpdir/macos-utun.err"
rc=$?
assert_eq 0 "$rc" "macOS addressless interface fallback exit code"
assert_eq macos-utun-fallback "$(cat "$tmpdir/macos-utun.out")" \
  "macOS addressless interface fallback stdout"
grep -q 'process samples may undercount received bytes; using utun0 interface delta estimate that can include unrelated traffic' \
  "$tmpdir/macos-utun.err" ||
  fail "macOS addressless interface fallback warning missing"
tail -n 3 "$tmpdir/macos-utun.err" | grep -q '^total 132.0KB$' ||
  fail "macOS addressless interface fallback total summary mismatch"
tail -n 3 "$tmpdir/macos-utun.err" | grep -q '^received 128.0KB$' ||
  fail "macOS addressless interface fallback received summary mismatch"
tail -n 3 "$tmpdir/macos-utun.err" | grep -q '^sent 4.0KB$' ||
  fail "macOS addressless interface fallback sent summary mismatch"
ok "macOS fallback parses addressless interface byte columns"

cat >"$tmpdir/bin/netstat" <<EOF
#!/usr/bin/env sh
state='$tmpdir/netstat-state'
count=\$(cat "\$state" 2>/dev/null || printf '0')
count=\$((count + 1))
printf '%s\n' "\$count" >"\$state"

if [ "\$count" -eq 1 ]; then
  rx=1000
  tx=2000
else
  rx=4200
  tx=2600
fi

cat <<NETSTAT
Name Mtu Network Address Ibytes Obytes
em0 1500 <Link#1> 00:11:22:33:44:55 \$rx \$tx
NETSTAT
EOF
chmod +x "$tmpdir/bin/netstat" || fail "chmod fake netstat failed"

for os in FreeBSD NetBSD OpenBSD; do
  rm -f "$tmpdir/netstat-state"
  NETTOTALIZER_FAKE_UNAME=$os PATH="$tmpdir/bin:$PATH" \
    ./nettotalizer sh -c 'printf "%s\n" bsd' \
    >"$tmpdir/bsd.out" 2>"$tmpdir/bsd.err"
  rc=$?
  assert_eq 0 "$rc" "$os exit code"
  assert_eq bsd "$(cat "$tmpdir/bsd.out")" "$os stdout preservation"
  grep -q 'BSD backend uses em0 interface delta estimate' "$tmpdir/bsd.err" ||
    fail "$os estimate warning missing"
  tail -n 3 "$tmpdir/bsd.err" | grep -q '^total 3.7KB$' ||
    fail "$os total summary mismatch"
  tail -n 3 "$tmpdir/bsd.err" | grep -q '^received 3.1KB$' ||
    fail "$os received summary mismatch"
  tail -n 3 "$tmpdir/bsd.err" | grep -q '^sent 600B$' ||
    fail "$os sent summary mismatch"
  ok "$os interface delta"
done
