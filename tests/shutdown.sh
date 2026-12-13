#!/usr/bin/env bash
# Exercise both stop callbacks and the nested registration interval.
set -u
source ./nettotalizer
dir=$1
platform=$2
mkdir "$dir" || exit 1

if [ "$platform" = registration ]; then
  # Pause the sampler between its asynchronous launch and PID assignment.
  nettop() { exec sleep 5; }
  cmd_pid=$$
  sampler_status=$dir/status
  sampler_released=$dir/released
  gate_fd=8
  set -T
  pause_registration() {
    if [ "$BASH_COMMAND" = 'nettop_pid=$!' ]; then
      echo "$!" >"$dir/nested"
      while [ ! -e "$dir/resume" ]; do sleep 0.01; done
    fi
  }
  trap pause_registration DEBUG
  macos_measurement_start
  trap - DEBUG
  for ((i=0; i<300; i++)); do
    [ -s "$dir/nested" ] && break
    sleep 0.01
  done
  kill -TERM "$sampler_pid" 2>/dev/null
  : >"$dir/resume"
  wait "$sampler_pid"
  [ -s "$dir/nested" ] || exit 1
  nested=$(cat "$dir/nested")
  if kill -0 "$nested" 2>/dev/null; then
    kill -TERM "$nested"
    echo "sampler left nested worker alive" >&2
    exit 1
  fi
  ! kill -0 "$sampler_pid" 2>/dev/null
  exit $?
fi

start() {
  # Like a tracer, reset the inherited ignored SIGINT and emit totals on INT.
  perl -e '
    use strict;
    my ($dir, $signal) = @ARGV;
    $SIG{ALRM} = sub { exit 1 };
    alarm 5;
    $SIG{$signal} = sub {
      select undef, undef, undef, .05;
      kill "TERM", getppid();
      select undef, undef, undef, .1;
      print "NETTOTALIZER_RX 2048\nNETTOTALIZER_TX 512\n";
      exit 0;
    };
    open(my $ready, ">", "$dir/ready") or die $!;
    close $ready;
    sleep 6;
  ' "$dir" "$signal" >"$dir/output" 8>&- &
  worker=$!
  bt_pid=$worker
  sampler_pid=$worker
}

ready() {
  local i
  for ((i=0; i<300; i++)); do
    [ -e "$dir/ready" ] && return 0
    run_gate_helper sleep 0.01
  done
  return 2
}

signal=TERM
[ "$platform" = linux ] && signal=INT
run_measured_command_lifecycle start ready true true "${platform}_measurement_stop" failed timeout \
  sh -c 'exit 42'
if kill -0 "$worker" 2>/dev/null; then
  kill -KILL "$worker" 2>/dev/null
  wait "$worker" 2>/dev/null
  echo "$platform worker still alive" >&2
  exit 1
fi
[ "$measured_command_exit_code" = 42 ] && [ "$(parse_bpftrace_totals <"$dir/output")" = '2048 512' ]
