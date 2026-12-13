#!/usr/bin/env bash
# Sourced lifecycle callbacks control interleavings with a real gated child.
set -u
source ./nettotalizer
prog=nettotalizer
dir=$1
mode=$2

# Inspect this shell's descriptors, including any close-on-exec copies.
# Duplicate each onto stdin before invoking Perl so fstat sees the open file.
has_gate() {
  local path identity
  read -r identity <"$dir/gate-id" || exit 1
  for path in /dev/fd/*; do
    if { perl -e 'exit !(-p STDIN && join(":", (stat STDIN)[0,1]) eq $ARGV[0])' \
        "$identity" <&"${path##*/}"; } 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

if [ "$mode" = helper ]; then
  has_gate && touch "$dir/helper-leak"
  exit 0
fi
if [ "$mode" = child ]; then
  if [ "$3" = ready ]; then
    read -r a <&8 && read -r b <&9 && [ "$a:$b" = eight:nine ] || touch "$dir/input-failed"
    has_gate && touch "$dir/child-leak"
  fi
  trap "exit 42" TERM
  echo launch >>"$dir/launch"
  for ((i=0; i<500; i++)); do sleep 0.01; done
  exit 99
fi

mkdir "$dir" || exit 1
sampler_released=$dir/released

if [ "$mode" = registering ]; then
  # Put TERM between background launch and assignment to the lifecycle PID.
  run_command_background_gated() {
    sleep 5 &
    echo "$!" >"$dir/pid"
    kill -TERM "$$"
    cmd_pid=$!
  }
fi

if [ "$mode" = read ]; then
  gate_fd=8
  run_command_background_gated touch "$dir/launch" 8</dev/null
  wait "$cmd_pid"
  [ "$?" = 1 ] && [ ! -e "$dir/launch" ]
  exit $?
fi

interrupt_when_ready() {
  local i
  for ((i=0; i<500; i++)); do
    if [ -s "$dir/launch" ]; then
      kill -TERM "$$"
      return
    fi
    sleep 0.01
  done
  echo "child failed to become ready" >&2
  exit 1
}

# Simulate loss on either side of the wrapper's liveness observation.
kill() {
  if [ "$command_phase" = releasing ] && [ "$1" = -0 ] && [ "$2" = "$cmd_pid" ]; then
    case "$mode" in
      gone|lost)
        local i
        for ((i=0; i<500; i++)); do
          builtin kill -0 "$cmd_pid" 2>/dev/null || break
          builtin kill -TERM "$cmd_pid" 2>/dev/null || true
          sleep 0.01
        done
        if builtin kill -0 "$cmd_pid" 2>/dev/null; then
          echo "could not establish shim loss for $mode" >&3
          builtin kill -KILL "$cmd_pid" 2>/dev/null || true
          wait "$cmd_pid" 2>/dev/null
          measured_command_cleanup
          exit 1
        fi
        [ "$mode" = lost ]
        return
        ;;
    esac
  fi
  builtin kill "$@"
}

printf() {
  if [ "$1" = '\n' ]; then
    echo write >>"$dir/writes"
    case "$mode" in
      rejected) kill -INT "$$"; return 1 ;;
    esac
  fi
  builtin printf "$@" || return
  if [ "$mode" = writing ] && [ "$1" = '\n' ]; then
    interrupt_when_ready
  fi
}

start() {
  original_pid=$cmd_pid
  if [ "$mode" = ready ]; then
    perl -e 'print join(":", (stat $ARGV[0])[0,1]), "\n"' "$measured_command_gate" >"$dir/gate-id"
    has_gate || touch "$dir/control-failed"
    sampler_status=$dir/status
    macos_measurement_start
    wait "$sampler_pid" || touch "$dir/control-failed"
  fi
  [ "$mode" != failure ]
}

ready() {
  if [ "$mode" = ready ]; then
    run_gate_helper bash "$0" "$dir" helper || touch "$dir/control-failed"
  fi
  case "$mode" in
    died) return 2 ;;
    timeout) return 1 ;;
  esac
}

rm() {
  # Inspect the real sampler on its first operation, before it execs a helper.
  if [ "$2" = "$dir/status" ]; then
    has_gate && touch "$dir/sampler-leak"
    exit 0
  fi
  if [ -p "$measured_command_gate" ]; then
    case "$mode" in failure|died) interrupt_when_ready ;; esac
  fi
  command rm "$@"
}

after_release() {
  case "$mode" in writing|lost|gone|rejected) ;; *) interrupt_when_ready ;; esac
  macos_measurement_after_release
}

stop() {
  echo "${1:-missing}" >>"$dir/stops"
  if [ "${1:-}" = normal ]; then
    [ -z "${cmd_pid:-}" ] || exit 1
    kill -TERM "$$"
  fi
}

run_measured_command_lifecycle start ready true after_release stop failed timeout \
  bash "$0" "$dir" child "$mode" 3>&2 8<<<eight 9<<<nine

case "$mode" in
  failure|died|gone|rejected) expected_stop=abort ;;
  *) expected_stop=normal ;;
esac
[ ! -e "$measured_command_gate" ] && [ "$(cat "$dir/stops")" = "$expected_stop" ] || exit 1
case "$mode" in
  gone|rejected|lost)
    [ ! -e "$dir/launch" ] && ! builtin kill -0 "$original_pid" 2>/dev/null || exit 1
    case "$mode" in
      lost)
        [ "$(cat "$dir/writes")" = write ] && [ -e "$sampler_released" ] &&
          [ "$measured_command_measurement_started" = 1 ] && [ "$measured_command_exit_code" = 143 ]
        ;;
      gone|rejected)
        [ ! -e "$sampler_released" ] && [ "$measured_command_measurement_started" = 0 ] || exit 1
        if [ "$mode" = gone ]; then
          [ ! -e "$dir/writes" ] && [ "$measured_command_exit_code" = 143 ]
        else
          [ "$(cat "$dir/writes")" = write ] && [ "$measured_command_exit_code" = 130 ]
        fi
        ;;
    esac
    exit $?
    ;;
esac
[ "$measured_command_exit_code" = 42 ] &&
  [ "$(cat "$dir/launch")" = launch ] &&
  [ ! -e "$dir/input-failed" ] && [ ! -e "$dir/control-failed" ] &&
  [ ! -e "$dir/sampler-leak" ] &&
  [ ! -e "$dir/helper-leak" ] && [ ! -e "$dir/child-leak" ] || exit 1
case "$mode" in
  failure|died) [ ! -e "$sampler_released" ] && [ "$measured_command_measurement_started" = 0 ] ;;
  *) [ -e "$sampler_released" ] && [ "$measured_command_measurement_started" = 1 ] ;;
esac
