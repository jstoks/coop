#!/usr/bin/env bats
bats_require_minimum_version 1.5.0

setup() {
  coop=${COOP:-$BATS_TEST_DIRNAME/../coop}
  export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state XDG_CONFIG_HOME=$BATS_TEST_TMPDIR/config
  unset COOP_TICKET COOP_SLOTS COOP_TOTAL
  line=$XDG_STATE_HOME/coop/line
  cd "$BATS_TEST_TMPDIR"
  slots 10
}

teardown() {
  local pids
  pids=$(jobs -p)
  [[ -z $pids ]] || kill -KILL $pids 2>/dev/null || true
}

slots() {
  mkdir -p "$XDG_CONFIG_HOME/coop"
  echo "$1" >"$XDG_CONFIG_HOME/coop/slots"
}

# Waits up to 10 s for a command to succeed.
eventually() {
  local i
  for ((i = 0; i < 100; i++)); do
    if "$@"; then return 0; fi
    sleep 0.1
  done
  echo "never true: $*"
  return 1
}

# Once the command whose errors go to the file has looked at the line, and once more.
is_waiting() {
  eventually grep -qF "coop: waiting for" "$1"
  sleep 0.7
}

in_line() { [[ $(ls "$line" 2>/dev/null | wc -l) -eq $1 ]]; }
gone() { ! kill -0 "$1" 2>/dev/null; }

# Holds slots until it's killed. Sets HOLDER.
hold() {
  "$coop" "$@" sleep 300 3>&- &
  HOLDER=$!
  eventually is_sleep "$HOLDER"
}
is_sleep() { [[ $(ps -o command= -p "$1") == "sleep 300" ]]; }

@test "passes the exit code, input, output and arguments through" {
  run --separate-stderr bash -c 'echo hi | "$1" bash -c "cat; echo err >&2; printf \"[%s]\" \"\$@\"; exit 7" x "a  b" "" "*"' _ "$coop"
  [ "$status" -eq 7 ]
  [ "$output" = $'hi\n[a  b][][*]' ]
  [ "$stderr" = err ]
}

@test "gives the command the number of slots" {
  run "$coop" sh -c 'echo $COOP_SLOTS/$COOP_TOTAL'
  [ "$output" = 2/10 ]
  run "$coop" -n 3 sh -c 'echo $COOP_SLOTS/$COOP_TOTAL'
  [ "$output" = 3/10 ]
  run "$coop" -n3 sh -c 'echo $COOP_SLOTS/$COOP_TOTAL'
  [ "$output" = 3/10 ]
  run "$coop" --slots 99 -- sh -c 'echo $COOP_SLOTS/$COOP_TOTAL'
  [ "$output" = 10/10 ]
}

@test "-p takes a part of the slots, rounded down but at least one" {
  for part in 1:10 2:5 3:3 4:2 10:1 11:1; do
    run "$coop" -p "${part%:*}" sh -c 'echo $COOP_SLOTS/$COOP_TOTAL'
    [ "$output" = "${part#*:}/10" ]
  done
  run "$coop" -p2 sh -c 'echo $COOP_SLOTS'
  [ "$output" = 5 ]
  slots 8
  run "$coop" --part 2 sh -c 'echo $COOP_SLOTS'
  [ "$output" = 4 ]
}

@test "commands that take a third run three at a time" {
  hold -p 3
  hold -p 3
  hold -p 3
  "$coop" -p 3 touch ran 2>err 3>&- &
  is_waiting err
  [ ! -e ran ]
  kill "$HOLDER"
  eventually test -e ran
}

@test "the slots default to the cores, also when the config is nonsense" {
  rm "$XDG_CONFIG_HOME/coop/slots"
  cores=$(getconf _NPROCESSORS_ONLN)
  run "$coop" sh -c 'echo $COOP_TOTAL'
  [ "$output" = "$cores" ]
  slots lots
  run --separate-stderr "$coop" sh -c 'echo $COOP_TOTAL'
  [ "$output" = "$cores" ]
  [[ $stderr == *"should hold a number of slots"* ]]
}

@test "changes nothing in the environment but its own variables" {
  export file=1 used=2 line=3 state=4 pid=5 said=6 total=7 slots=8
  # Bash 3.2 drops OLDPWD itself.
  before=$(env | grep -vE '^(_|OLDPWD|COOP_[A-Z]+)=' | sort)
  after=$("$coop" env | grep -vE '^(_|OLDPWD|COOP_[A-Z]+)=' | sort)
  diff <(echo "$before") <(echo "$after")
}

@test "commands that fit run together, and the next one waits" {
  hold -n 5
  hold -n 5
  "$coop" -n 1 touch ran 2>err 3>&- &
  is_waiting err
  [ ! -e ran ]
  grep -F "waiting for 1 of 10 slots, behind 2: sleep 300" err
  kill "$HOLDER"
  eventually test -e ran
  eventually grep -F "going after" err
}

@test "a small command doesn't pass a big one that's waiting" {
  hold -n 5
  "$coop" -p 1 touch big 2>/dev/null 3>&- &
  eventually in_line 2
  "$coop" -n 1 sh -c 'test -e big && touch small' 2>err 3>&- &
  is_waiting err
  [ ! -e big ] && [ ! -e small ]
  kill "$HOLDER"
  eventually test -e small
}

@test "under a rush, never more than the slots are in use, and all get their turn" {
  for i in {1..40}; do
    "$coop" -n $((i % 5 + 1)) bash -c '
      echo "+$COOP_SLOTS" >>log; sleep 0.$((RANDOM % 3 + 1)); echo "-$COOP_SLOTS" >>log
    ' 2>/dev/null 3>&- &
  done
  wait
  [ "$(grep -c + log)" -eq 40 ]
  awk '{ n += $1; if (n > max) max = n } END { print "most in use:", max; exit !(max <= 10 && max > 5 && n == 0) }' log
}

@test "runs in the order they came" {
  hold -p 1
  for i in {1..8}; do
    "$coop" -p 1 sh -c "echo $i >>order" 2>/dev/null 3>&- &
    eventually in_line $((i + 1))
  done
  kill "$HOLDER"
  wait
  [ "$(tr -d '\n' <order)" = 12345678 ]
}

@test "a killed command or waiter gives up its place" {
  hold -p 1
  holder=$HOLDER
  "$coop" touch waiter 2>/dev/null 3>&- &
  waiter=$!
  eventually in_line 2
  "$coop" touch last 2>/dev/null 3>&- &
  eventually in_line 3
  kill -KILL "$waiter"
  kill -KILL "$holder"
  eventually test -e last
  [ ! -e waiter ]
}

@test "a waiter that's stopped leaves the line at once" {
  hold -p 1
  for signal in TERM:143 HUP:129; do
    "$coop" touch ran 2>/dev/null 3>&- &
    waiter=$!
    eventually in_line 2
    kill -"${signal%:*}" "$waiter"
    status=0
    wait "$waiter" || status=$?
    [ "$status" -eq "${signal#*:}" ]
    in_line 1
  done
  [ ! -e ran ]
}

@test "signals reach the command itself" {
  hold -p 1
  kill -TERM "$HOLDER"
  status=0
  wait "$HOLDER" || status=$?
  [ "$status" -eq 143 ]
}

@test "a ticket whose PID belongs to another process now doesn't hold slots" {
  mkdir -p "$line"
  printf '%s\n' $$ some-other-start 10 0 /x old >"$line/000000000001-0000000001"
  : >"$line/000000000002-0000000002"
  run "$coop" echo ok
  [ "$output" = ok ]
  [ ! -e "$line/000000000001-0000000001" ]
  [ ! -e "$line/000000000002-0000000002" ]
}

@test "a coop killed while it chose its number doesn't block the others" {
  mkdir -p "$XDG_STATE_HOME/coop/choosing"
  printf '%s\n' 999999 gone 1 0 /x old >"$XDG_STATE_HOME/coop/choosing/999999"
  run "$coop" echo ok
  [ "$output" = ok ]
}

@test "the time zone and language of a caller don't matter" {
  TZ=Asia/Tokyo LC_ALL=fr_FR.UTF-8 hold -p 1
  TZ=America/New_York "$coop" touch ran 2>err 3>&- &
  is_waiting err
  [ ! -e ran ]
  in_line 2
}

@test "a nested coop runs at once on the slots already held" {
  run "$coop" -n 4 "$coop" sh -c 'echo $COOP_SLOTS'
  [ "$output" = 2 ]
  run "$coop" -n 1 "$coop" sh -c 'echo $COOP_SLOTS'
  [ "$output" = 1 ]
  run "$coop" -n 4 "$coop" -n 8 sh -c 'echo $COOP_SLOTS'
  [ "$output" = 4 ]
  run "$coop" -n 8 "$coop" -n 1 "$coop" sh -c 'echo $COOP_SLOTS'
  [ "$output" = 1 ]
  run "$coop" -n 4 "$coop" -p 2 sh -c 'echo $COOP_SLOTS'
  [ "$output" = 4 ]
  run "$coop" -n 4 "$coop" -p 5 sh -c 'echo $COOP_SLOTS'
  [ "$output" = 2 ]
}

@test "a nested coop doesn't wait behind others, or give the slots up" {
  "$coop" -p 1 sh -c "until [ -e go ]; do sleep 0.1; done; '$coop' touch nested; exec sleep 300" 3>&- &
  holder=$!
  eventually in_line 1
  "$coop" touch after 2>err 3>&- &
  is_waiting err
  touch go
  eventually test -e nested
  sleep 0.7
  [ ! -e after ]
  kill "$holder"
  eventually test -e after
}

@test "a ticket left in the environment by a command that ended isn't honored" {
  export COOP_TICKET COOP_SLOTS=10
  COOP_TICKET=$("$coop" sh -c 'echo $COOP_TICKET')
  hold -p 1
  "$coop" touch ran 2>err 3>&- &
  is_waiting err
  [ ! -e ran ]
}

@test "keeps its place when the machine can't tell the time" {
  mkdir bin
  printf '#!/bin/sh\nexit 1\n' >bin/date
  chmod +x bin/date
  PATH=$PWD/bin:$PATH hold -p 1
  "$coop" touch ran 2>err 3>&- &
  is_waiting err
  [ ! -e ran ]
}

@test "waits again when someone clears the folder" {
  hold -p 1
  "$coop" touch ran 2>/dev/null 3>&- &
  eventually in_line 2
  rm -r "$XDG_STATE_HOME/coop"
  eventually test -e ran
}

@test "lowering the slots never leaves a waiter stuck" {
  hold -p 1
  "$coop" -n 8 touch ran 2>/dev/null 3>&- &
  eventually in_line 2
  slots 2
  kill "$HOLDER"
  eventually test -e ran
}

@test "runs the command anyway, with a warning, when it can't keep a line" {
  touch "$XDG_STATE_HOME"
  run --separate-stderr "$coop" -n 2 sh -c 'echo $COOP_SLOTS; exit 3'
  [ "$status" -eq 3 ]
  [ "$output" = 2 ]
  [[ $stderr == *"running without waiting"* ]]
}

@test "a missing command fails at once, and one that can't start leaves the line" {
  hold -p 1
  run -127 "$coop" no-such-command
  kill "$HOLDER"
  printf '#!/no/such/interpreter\n' >broken
  chmod +x broken
  run "$coop" ./broken
  [ "$status" -ne 0 ]
  run "$coop" echo ok
  [ "$output" = ok ]
}

@test "status shows who runs and who waits" {
  run "$coop" --status
  [ "$output" = "0 of 10 slots in use" ]
  hold -n 7
  "$coop" -n 4 true 2>/dev/null 3>&- &
  eventually in_line 2
  run "$coop" --status
  [ "${lines[0]}" = "7 of 10 slots in use" ]
  [[ $output =~ running\ +7\ .*sleep\ 300 ]]
  [[ $output =~ waiting\ +4\ .*true ]]
}

@test "bad usage exits 2" {
  for args in "" "-n" "-n 0 true" "-n x true" "-n0 true" "-p" "-p 0 true" "-p x true" "-p0 true" "-n 2 -p 2 true" "--nope true" "--status true"; do
    run "$coop" $args
    [ "$status" -eq 2 ]
  done
  run "$coop" --help
  [ "$status" -eq 0 ]
}
