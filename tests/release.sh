#!/usr/bin/env bash
# Sourced lifecycle callbacks control interleavings with a real gated child.
set -u
source ./nettotalizer
prog=nettotalizer
dir=$1
mode=$2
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
        builtin kill -TERM "$cmd_pid"
        while builtin kill -0 "$cmd_pid" 2>/dev/null; do sleep 0.01; done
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

check_gate() {
  if { : >&8; } 2>/dev/null; then touch "$dir/leak"; fi
}

start() {
  check_gate &
  wait "$!"
  [ "$mode" != failure ]
}

ready() {
  check_gate
  case "$mode" in
    died) return 2 ;;
    timeout) return 1 ;;
  esac
}

rm() {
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
  check_gate
  echo stop >>"$dir/stops"
}

run_measured_command_lifecycle start ready check_gate after_release stop failed timeout \
  bash -c '
    if { : >&8; } 2>/dev/null; then touch "$1/leak"; fi
    trap "exit 42" TERM
    echo launch >>"$1/launch"
    for ((i=0; i<500; i++)); do sleep 0.01; done
    exit 99
  ' child "$dir"

[ ! -e "$measured_command_gate" ] && [ "$(cat "$dir/stops")" = stop ] || exit 1
case "$mode" in
  gone|rejected|lost)
    [ ! -e "$dir/launch" ] && ! builtin kill -0 "$cmd_pid" 2>/dev/null || exit 1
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
  [ ! -e "$dir/leak" ] || exit 1
case "$mode" in
  failure|died) [ ! -e "$sampler_released" ] && [ "$measured_command_measurement_started" = 0 ] ;;
  *) [ -e "$sampler_released" ] && [ "$measured_command_measurement_started" = 1 ] ;;
esac
