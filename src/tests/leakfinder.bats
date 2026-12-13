#!/usr/bin/env bats
# leakfinder: each test runs a small python3 program that misbehaves in one way and checks the verdict.

bats_require_minimum_version 1.5.0

setup() {
	cd "$BATS_TEST_DIRNAME/.."
	command -v python3 > /dev/null || skip "python3 needed for the fixtures"
}

watch() { ./leakfinder -t "$1" -i 0.4 -- python3 -c "$2"; }

@test "help comes from the header" {
	run ./leakfinder --help
	[ "$status" -eq 0 ]
	[[ $output == *"watch a running program for leaks"* ]]
}

@test "usage errors exit 2" {
	run ./leakfinder
	[ "$status" -eq 2 ]
	run ./leakfinder -t abc 1
	[ "$status" -eq 2 ]
	run ./leakfinder deep nonsense
	[ "$status" -eq 2 ]
}

@test "a missing command is reported at once" {
	run -127 ./leakfinder -- no-such-program-xyz
	[ "$status" -eq 127 ]
}

@test "a quiet program is fine" {
	run watch 3 'import time; time.sleep(30)'
	[ "$status" -eq 0 ]
	[[ $output != *PROBLEM* ]]
	[[ $output != *WATCH* ]]
}

@test "steadily growing memory is a leak" {
	run watch 5 'import time
b = []
while True:
    x = bytearray(2 * 1024 * 1024)
    for i in range(0, len(x), 4096): x[i] = 1
    b.append(x)
    time.sleep(0.2)'
	[ "$status" -eq 1 ]
	[[ $output == *"PROBLEM  memory"* ]]
}

@test "descriptors that are never closed are found and typed" {
	run watch 5 'import time
f = []
while True:
    f.append(open("/dev/null"))
    time.sleep(0.15)'
	[ "$status" -eq 1 ]
	[[ $output == *"PROBLEM  fds"* ]]
	[[ $output == *"files +"* ]]
}

@test "threads that pile up are found" {
	run watch 5 'import threading, time
while True:
    threading.Thread(target=time.sleep, args=(1000,), daemon=True).start()
    time.sleep(0.15)'
	[ "$status" -eq 1 ]
	[[ $output == *"PROBLEM  threads"* ]]
}

@test "a busy loop is called spinning" {
	run watch 5 'while True: pass'
	[ "$status" -eq 1 ]
	[[ $output == *"WATCH    spinning"* ]]
}

@test "two threads waking each other make a switch storm" {
	run watch 5 'import threading, time
a = threading.Event(); b = threading.Event()
def ping():
    while True: a.wait(); a.clear(); b.set()
def pong():
    while True: b.wait(); b.clear(); a.set()
threading.Thread(target=ping, daemon=True).start()
threading.Thread(target=pong, daemon=True).start()
a.set(); time.sleep(60)'
	[ "$status" -eq 1 ]
	[[ $output == *"switch storm"* ]]
}

@test "a crash names the signal" {
	run watch 6 'import os, signal, time
time.sleep(1); os.kill(os.getpid(), signal.SIGSEGV)'
	[ "$status" -eq 1 ]
	[[ $output == *"PROBLEM  crash"* ]]
	[[ $output == *SEGV* ]]
}

@test "a non-zero exit is reported with its status" {
	run watch 6 'import sys, time
time.sleep(1); sys.exit(3)'
	[ "$status" -eq 1 ]
	[[ $output == *"status 3"* ]]
}

@test "a program that ends by itself is ok" {
	run watch 6 'import time; time.sleep(1)'
	[ "$status" -eq 0 ]
	[[ $output == *"finished by itself"* ]]
}

@test "attach by pid, and by name without matching itself" {
	python3 -c 'import time; time.sleep(30)' lfx-fixture &
	local pid=$!
	sleep 0.3
	run ./leakfinder -t 2 -i 0.5 "$pid"
	[ "$status" -eq 0 ]
	run ./leakfinder -t 2 -i 0.5 lfx-fixture
	kill "$pid"
	[ "$status" -eq 0 ]
	[[ $output == *"(pid $pid)"* ]]
}

@test "--csv writes one S line per sample" {
	local f="$BATS_TEST_TMPDIR/samples.tsv"
	run ./leakfinder -t 2 -i 0.5 --csv "$f" -- python3 -c 'import time; time.sleep(30)'
	[ "$status" -eq 0 ]
	[ "$(grep -c '^S' "$f")" -ge 3 ]
}

@test "scan lists the process that grows" {
	python3 -c 'import time
b = []
while True:
    x = bytearray(2 * 1024 * 1024)
    for i in range(0, len(x), 4096): x[i] = 1
    b.append(x)
    time.sleep(0.2)' &
	local pid=$!
	run ./leakfinder scan -t 3 -n 5
	kill "$pid"
	[[ $output == *"$pid"* ]]
}

@test "deep without valgrind or heaptrack says what is missing" {
	command -v valgrind > /dev/null && skip "valgrind is installed"
	run ./leakfinder deep race -- true
	[ "$status" -eq 3 ]
	[[ $output == *valgrind* ]]
}
