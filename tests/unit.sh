#!/usr/bin/env bash
# Unit tests for the pure modules inside nettotalizer.
#
# These source the script instead of executing it, so each extracted module can
# be exercised through its own interface with canned input — no fake nettop,
# netstat, or bpftrace processes required. Sourcing is only possible because the
# dispatch is behind a main guard; the first test pins that contract.
set -u

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)

fail() { echo "not ok - $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }

assert_eq() {
  local expected=$1 actual=$2 label=$3
  if [ "$actual" != "$expected" ]; then
    fail "$label: expected '$expected', got '$actual'"
  fi
}

assert_contains() {
  local needle=$1 haystack=$2 label=$3
  if ! printf '%s\n' "$haystack" | grep -Fq -- "$needle"; then
    fail "$label: expected output to contain '$needle', got '$haystack'"
  fi
}

# Keystone: the script is sourceable without running dispatch.
src_out=$( ( set --; source "$repo_root/nettotalizer" ) 2>&1 )
src_rc=$?
assert_eq 0 "$src_rc" "sourcing nettotalizer does not run dispatch"
if printf '%s\n' "$src_out" | grep -q 'Usage:'; then
  fail "sourcing nettotalizer printed usage (main guard missing)"
fi
ok "script is sourceable without running"

# Load the modules under test for everything below. Clear positional parameters
# first as defense-in-depth: the main guard already blocks sourced dispatch
# today, so this only guards against a future guard or top-level-arg change
# leaking a stray harness arg into dispatch.
set --
source "$repo_root/nettotalizer"
assert_eq "nettotalizer" "$prog" "sourcing sets prog from nettotalizer path"
ok "sourced prog name"

nounset_state=$(bash -c 'set +u; source "$1"; set -o | awk "/^nounset[[:space:]]/ { print \$2 }"' _ "$repo_root/nettotalizer")
assert_eq "off" "$nounset_state" "sourcing nettotalizer preserves caller nounset state"
ok "sourcing preserves nounset state"

direct_help_out=$("$repo_root/nettotalizer" --help 2>&1)
direct_help_rc=$?
assert_eq 64 "$direct_help_rc" "direct --help exits with usage status"
assert_contains "Usage: nettotalizer <command> [args...]" "$direct_help_out" "direct --help prints nettotalizer usage"
ok "direct help"

stdin_help_out=$(cat "$repo_root/nettotalizer" | bash -s -- --help 2>&1)
stdin_help_rc=$?
assert_eq 64 "$stdin_help_rc" "stdin --help exits with usage status"
assert_contains "Usage:" "$stdin_help_out" "stdin --help prints usage"
ok "stdin help"

assert_wait_for_command_recovers_interrupted_exit_127() {
  local wait_calls=0
  local kill_calls=0
  local rc

  cmd_pid=424242

  wait() {
    wait_calls=$((wait_calls + 1))
    case $wait_calls in
      1)
        wait_for_command_signal_seen=1
        return 143
        ;;
      2)
        return 127
        ;;
      *)
        fail "wait_for_command called wait too many times"
        ;;
    esac
  }

  kill() {
    if [ "${1:-}" = "-0" ] && [ "${2:-}" = "$cmd_pid" ]; then
      kill_calls=$((kill_calls + 1))
      return 1
    fi

    fail "wait_for_command called unexpected kill: $*"
  }

  wait_for_command
  rc=$?
  unset -f wait
  unset -f kill
  unset cmd_pid

  assert_eq 127 "$rc" "interrupted wait recovery preserves child exit 127"
  assert_eq 2 "$wait_calls" "interrupted wait recovery reaps child status"
  assert_eq 1 "$kill_calls" "interrupted wait recovery checks child liveness"
  ok "wait_for_command preserves exit 127 after interrupted wait"
}

assert_wait_for_command_keeps_normal_reaped_status() {
  local wait_calls=0
  local kill_calls=0
  local rc

  cmd_pid=434343

  wait() {
    wait_calls=$((wait_calls + 1))
    case $wait_calls in
      1) return 42 ;;
      *) fail "wait_for_command recovered without an interrupted wait" ;;
    esac
  }

  kill() {
    if [ "${1:-}" = "-0" ] && [ "${2:-}" = "$cmd_pid" ]; then
      kill_calls=$((kill_calls + 1))
      return 1
    fi

    fail "wait_for_command called unexpected kill: $*"
  }

  wait_for_command
  rc=$?
  unset -f wait
  unset -f kill
  unset cmd_pid

  assert_eq 42 "$rc" "normal wait keeps child status when child is gone"
  assert_eq 1 "$wait_calls" "normal wait does not run recovery wait"
  assert_eq 1 "$kill_calls" "normal wait checks child liveness"
  ok "wait_for_command keeps normal reaped status"
}

assert_wait_for_command_recovers_interrupted_exit_42() {
  local wait_calls=0
  local kill_calls=0
  local rc

  cmd_pid=454545

  wait() {
    wait_calls=$((wait_calls + 1))
    case $wait_calls in
      1)
        wait_for_command_signal_seen=1
        return 143
        ;;
      2)
        return 42
        ;;
      *)
        fail "wait_for_command called wait too many times"
        ;;
    esac
  }

  kill() {
    if [ "${1:-}" = "-0" ] && [ "${2:-}" = "$cmd_pid" ]; then
      kill_calls=$((kill_calls + 1))
      return 1
    fi

    fail "wait_for_command called unexpected kill: $*"
  }

  wait_for_command
  rc=$?
  unset -f wait
  unset -f kill
  unset cmd_pid

  # 42 is a distinctive non-sentinel status: a recovery that leaked an ambiguous
  # 127 (bash's "no such job" status) instead of the real child status would fail.
  assert_eq 42 "$rc" "interrupted wait recovery returns the verbatim child status"
  assert_eq 2 "$wait_calls" "interrupted wait recovery reaps child status"
  ok "wait_for_command returns the recovered child status after interrupted wait"
}

assert_forward_handlers_flag_signal_seen() {
  local cmd_pid=515151
  local wait_for_command_signal_seen

  # Stub kill so the handlers exercise only the flag, not real signal delivery.
  kill() { return 0; }

  wait_for_command_signal_seen=0
  forward_int
  assert_eq 1 "$wait_for_command_signal_seen" "forward_int marks a forwarded signal"

  wait_for_command_signal_seen=0
  forward_term
  assert_eq 1 "$wait_for_command_signal_seen" "forward_term marks a forwarded signal"

  unset -f kill
  ok "forward handlers flag a forwarded signal"
}

# A worker killed by TERM and a wait interrupted by TERM both yield 143.
# Only the latter leaves a wait outstanding.
assert_sampler_drained() {
  local sampler_pid=1234 waits=0 command_phase=finishing
  kill() { return 0; }
  wait() {
    waits=$((waits + 1))
    if [ "$waits" -eq 1 ]; then
      interrupt_measured_command TERM 143
    elif [ "$waits" -gt 2 ]; then
      exit 1
    fi
    return 143
  }
  macos_measurement_stop normal
  unset -f wait kill
  assert_eq 2 "$waits" "retry only the interrupted sampler wait"
  ok "sampler shutdown drains interrupted wait"
}
assert_sampler_drained

assert_wait_for_command_recovers_interrupted_exit_127
assert_wait_for_command_recovers_interrupted_exit_42
assert_wait_for_command_keeps_normal_reaped_status
assert_forward_handlers_flag_signal_seen

# format_bytes is already pure; characterize it now that it is reachable.
assert_eq "0B"      "$(format_bytes 0)"          "format_bytes: zero"
assert_eq "1023B"   "$(format_bytes 1023)"       "format_bytes: sub-KB boundary"
assert_eq "1.0KB"   "$(format_bytes 1024)"       "format_bytes: KB boundary"
assert_eq "1.5KB"   "$(format_bytes 1536)"       "format_bytes: fractional KB"
assert_eq "1.0MB"   "$(format_bytes 1048576)"    "format_bytes: MB boundary"
assert_eq "1.00GB"  "$(format_bytes 1073741824)" "format_bytes: GB boundary"
ok "format_bytes"

# ---------------------------------------------------------------------------
# parse_bpftrace_totals: bpftrace END output -> "rx tx" or surviving direction on failure
# ---------------------------------------------------------------------------
out=$(printf 'NETTOTALIZER_READY\nNETTOTALIZER_RX 2048\nNETTOTALIZER_TX 512\n' | parse_bpftrace_totals)
assert_eq "2048 512" "$out" "bpftrace totals: basic rx/tx"

out=$(printf 'NETTOTALIZER_RX 10\nNETTOTALIZER_RX 2048\nNETTOTALIZER_TX 1\nNETTOTALIZER_TX 512\n' | parse_bpftrace_totals)
assert_eq "2048 512" "$out" "bpftrace totals: last value wins"

out=$(printf 'NETTOTALIZER_READY\n' | parse_bpftrace_totals)
assert_eq 1 "$?" "bpftrace totals: readiness alone is not a measurement"
assert_eq "" "$out" "bpftrace totals: no surviving direction"

out=$(printf 'NETTOTALIZER_RX 0\nNETTOTALIZER_TX 0\n' | parse_bpftrace_totals)
assert_eq 0 "$?" "bpftrace totals: explicit zeroes are usable"
assert_eq "0 0" "$out" "bpftrace totals: measured zeroes"

out=$(printf 'NETTOTALIZER_RX 1536\n' | parse_bpftrace_totals)
assert_eq 1 "$?" "bpftrace totals: missing TX"
assert_eq "RX 1536" "$out" "bpftrace totals: preserve known RX"

out=$(printf 'NETTOTALIZER_RX 10\nNETTOTALIZER_TX 512\nNETTOTALIZER_RX 20bad\n' | parse_bpftrace_totals)
assert_eq 1 "$?" "bpftrace totals: malformed final RX invalidates earlier value"
assert_eq "TX 512" "$out" "bpftrace totals: preserve known TX"
ok "parse_bpftrace_totals"

# ---------------------------------------------------------------------------
# parse_nettop_samples: accumulated nettop CSV snapshots -> "samples rx tx [known_rx known_tx]"
# ---------------------------------------------------------------------------
out=$(printf '%s\n' ',bytes_in,bytes_out,' 'bash.123,100,200,' 'curl.456,300,400,' | parse_nettop_samples)
assert_eq "2 400 600" "$out" "nettop samples: sums distinct PIDs"

out=$(printf '%s\n' ',bytes_in,bytes_out,' 'bash.123,100,200,' ',bytes_in,bytes_out,' 'curl.123,150,250,' | parse_nettop_samples)
assert_eq "2 150 250" "$out" "nettop samples: dedupes exec rename, keeps max"

out=$(printf '%s\n' ',bytes_in,bytes_out,' | parse_nettop_samples)
assert_eq 0 "$?" "nettop samples: valid header alone is undamaged"
assert_eq "0 0 0" "$out" "nettop samples: header-only reports zero samples"

# A zero-byte data row is still a sample: samples=1 must differ from samples=0,
# because run_macos distinguishes an empty capture from measured zero.
out=$(printf '%s\n' ',bytes_in,bytes_out,' 'bash.123,0,0,' | parse_nettop_samples)
assert_eq 0 "$?" "nettop samples: measured zero is undamaged"
assert_eq "1 0 0" "$out" "nettop samples: zero-byte row still counts as sampled"

# Columns are discovered by header name, not position: a swapped header still maps
# rx/tx correctly.
out=$(printf '%s\n' ',bytes_out,bytes_in,' 'curl.456,400,300,' | parse_nettop_samples)
assert_eq "1 300 400" "$out" "nettop samples: maps columns by header, not position"

out=$(printf '%s\n' ',bytes_in,bytes_out,' 'curl.456,300,' | parse_nettop_samples)
assert_eq 1 "$?" "nettop samples: missing TX signals damage"
assert_eq "0 0 0 300 -" "$out" "nettop samples: RX alone is diagnostic only"

out=$(printf '%s\n' ',bytes_in,bytes_out,' 'bash.42,9007199254740993,-' 'curl.42,200,?' 'curl.42,,0' 'sh.43,2,-' | parse_nettop_samples)
assert_eq 1 "$?" "nettop samples: disjoint observations remain damaged"
assert_eq "0 0 0 9007199254740995 0" "$out" "nettop samples: separate directional maxima across exec"

out=$(printf '%s\n' ',bytes_in,bytes_out,bytes_out,' | parse_nettop_samples)
assert_eq 1 "$?" "nettop samples: duplicate header alone signals damage"
assert_eq "0 0 0 - -" "$out" "nettop samples: malformed header has no evidence"

out=$(printf '%s\n' ',bytes_in,bytes_out,' ',bytes_in,bad,' 'curl.42,30,60,' | parse_nettop_samples)
assert_eq "0 0 0 - -" "$out" "nettop samples: malformed repeated header clears columns"
ok "parse_nettop_samples"

# ---------------------------------------------------------------------------
# parse_interface_bytes: locate Ibytes/Obytes by header, counted from the right
# so one rule spans macOS, addressless macOS VPN rows, and BSD layouts.
# ---------------------------------------------------------------------------
macos_std=$(printf '%s\n' \
  'Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll' \
  'lo0 16384 <Link#1> 100 0 5000 100 0 5000 0' \
  'en0 1500 <Link#5> 00:11:22:33:44:55 10 0 1000 20 0 2000 0' \
  'en0 1500 192.168.1/24 192.168.1.5 10 0 1000 20 0 2000 0')
out=$(printf '%s\n' "$macos_std" | parse_interface_bytes en0)
assert_eq "1000 2000" "$out" "interface bytes: macOS standard row"
out=$(printf '%s\n' "$macos_std" | parse_interface_bytes lo0)
assert_eq "5000 5000" "$out" "interface bytes: selects the named interface"

# When an address-family row precedes the <Link#...> row with different counters,
# the Link row must win (preserves the historical macOS selection).
macos_reordered=$(printf '%s\n' \
  'Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll' \
  'en0 1500 192.168.1/24 192.168.1.5 10 0 9999 20 0 8888 0' \
  'en0 1500 <Link#5> 00:11:22:33:44:55 10 0 1000 20 0 2000 0')
out=$(printf '%s\n' "$macos_reordered" | parse_interface_bytes en0)
assert_eq "1000 2000" "$out" "interface bytes: prefers the Link row over address-family rows"

macos_utun=$(printf '%s\n' \
  'Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll' \
  'utun0 1380 <Link#23> 10 0 132072 20 0 6096 0')
out=$(printf '%s\n' "$macos_utun" | parse_interface_bytes utun0)
assert_eq "132072 6096" "$out" "interface bytes: addressless macOS VPN row"

# Realistic BSD layout: packet/error/drop columns surround the byte columns, so
# the right-edge offset has to skip the trailing Opkts/Oerrs/Obytes/Coll group.
bsd=$(printf '%s\n' \
  'Name Mtu Network Address Ipkts Ierrs Idrop Ibytes Opkts Oerrs Obytes Coll' \
  'em0 1500 <Link#1> 00:11:22:33:44:55 100 0 0 4200 200 0 2600 0')
out=$(printf '%s\n' "$bsd" | parse_interface_bytes em0)
assert_eq "4200 2600" "$out" "interface bytes: realistic BSD layout"

out=$(printf '%s\n' "$bsd" | parse_interface_bytes wg0); rc=$?
assert_eq "" "$out" "interface bytes: absent interface yields no output"
assert_eq 1 "$rc" "interface bytes: absent interface yields nonzero status"
# Interface names are literal tokens, even when awk sees equal numbers.
out=$(printf '%s\n' 'Name Mtu Network Address Ibytes Obytes' \
  '1e00 1500 <Link#1> 00:11:22:33:44:55 131072 2000' \
  '1e0 1500 <Link#2> 00:11:22:33:44:56 0 2000' | parse_interface_bytes 1e0)
assert_eq "0 2000" "$out" "interface bytes: exact name"

# A missing Coll on the preferred link row does not make it addressless.
if printf '%s\n' "${macos_reordered% 0}" | parse_interface_bytes en0 >/dev/null; then
  fail "shifted counters accepted"
fi
if printf '%s\n' "${macos_std/Ierrs/Ibytes}" | parse_interface_bytes en0 >/dev/null; then
  fail "ambiguous header accepted"
fi
ok "parse_interface_bytes"

# ---------------------------------------------------------------------------
# A real zero opens a window. A route change must not switch the closing read.
route() { printf 'interface: %s\n' "$default"; }
netstat() {
  [ "$*" = "-ibn -I em0" ] || return 1
  echo 'Name Mtu Network Address Ibytes Obytes'
  echo "em0 1500 <Link#1> 00:11:22:33:44:55 $received 42"
}
default=em0
received=0
begin_interface bsd || fail "real zero baseline"
default=em1
received=9007199254740991
finish_interface || fail "close on original interface"
assert_eq "em0 9007199254740991 0" "$iface $iface_rx_delta $iface_tx_delta" "exact interface differences"
default=em0
received=9007199254740992
if begin_interface bsd; then
  fail "out-of-range counter accepted"
fi
route() { echo 'interface: em0'; return 1; }
netstat() { echo 'default gateway em0'; return 1; }
if [ -n "$(default_interface)" ]; then
  fail "used output from failed route lookup"
fi
unset -f route netstat
ok "interface measurement"

# ---------------------------------------------------------------------------
# should_use_interface_fallback: prefer the interface delta only when process
# samples may have undercounted received bytes.
# ---------------------------------------------------------------------------
should_use_interface_fallback 0 70000 && r=use || r=keep
assert_eq use "$r" "fallback: zero process rx, large interface delta -> use"

should_use_interface_fallback 0 1000 && r=use || r=keep
assert_eq keep "$r" "fallback: small interface delta -> keep process"

should_use_interface_fallback 100000 250000 && r=use || r=keep
assert_eq use "$r" "fallback: interface delta more than doubles process rx -> use"

should_use_interface_fallback 100000 150000 && r=use || r=keep
assert_eq keep "$r" "fallback: interface delta within margin -> keep process"

# Isolate the 2x guard: delta beats process by >64KB but is not >2x -> keep.
should_use_interface_fallback 200000 350000 && r=use || r=keep
assert_eq keep "$r" "fallback: delta beats process by >64KB but not 2x -> keep process"

# Strict boundaries: the absolute 64KB floor, the +64KB margin, and the 2x guard
# all use -gt, so the threshold value itself must not trigger fallback.
should_use_interface_fallback 0 65536 && r=use || r=keep
assert_eq keep "$r" "fallback: exactly 64KB does not cross the floor"
should_use_interface_fallback 0 65537 && r=use || r=keep
assert_eq use "$r" "fallback: one byte over 64KB crosses the floor"

should_use_interface_fallback 10000 75536 && r=use || r=keep
assert_eq keep "$r" "fallback: exactly process+64KB does not cross the margin"
should_use_interface_fallback 10000 75537 && r=use || r=keep
assert_eq use "$r" "fallback: one byte over process+64KB crosses the margin"

should_use_interface_fallback 100000 200000 && r=use || r=keep
assert_eq keep "$r" "fallback: exactly 2x process rx does not cross the guard"
should_use_interface_fallback 100000 200001 && r=use || r=keep
assert_eq use "$r" "fallback: one byte over 2x process rx crosses the guard"
ok "should_use_interface_fallback"
