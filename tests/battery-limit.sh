#!/bin/sh
# tests/battery-limit.sh - logic tests for battery-limit against a fake sysfs.
# No hardware, no root:  sh tests/battery-limit.sh
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
PS_ROOT=$(CDPATH= cd -- "$HERE/.." && pwd -P)
. "$PS_ROOT/lib/common.sh"
. "$PS_ROOT/lib/battery/common.sh"
log() { :; }; warn() { :; }; err() { :; }; bl_log() { :; }; bl_sleep() { :; }

T=$(mktemp -d "${TMPDIR:-/tmp}/bl-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
export BL_SYSFS=$T/ps BL_STATE_DIR=$T/state BL_CONF=$T/conf
BAT=$BL_SYSFS/bat USB=$BL_SYSFS/usb CHG=$BL_SYSFS/chglim

PASS=0 FAIL=0
check() {  # description expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s (expected %s, got %s)\n' "$1" "$2" "$3"; fi
}

fixture() {  # cap temp status current online
    mkdir -p "$BAT" "$USB" "$CHG"
    printf 'Battery\n' > "$BAT/type"
    set_bat "$@"
    printf 'USB\n' > "$USB/type"
    printf 'Unknown\n' > "$CHG/type"
    printf '[auto] inhibit-charge\n' > "$CHG/charge_behaviour"
}
set_bat() {
    printf '%s\n' "$1" > "$BAT/capacity"
    printf '%s\n' "$2" > "$BAT/temp"
    printf '%s\n' "$3" > "$BAT/status"
    printf '%s\n' "$4" > "$BAT/current_now"
    printf '%s\n' "$5" > "$USB/online"
}
dec() { BL_CAP=$1; BL_TEMP=${2:-300}; BL_ONLINE=${3:-1}; bl_decide; }

bl_defaults

# 1. hysteresis: stop at STOP, resume at START, hold in between
dec 55; check "starts allowing in the middle" ALLOW "$BL_NEXT"
dec 60; check "holds at STOP" HOLD "$BL_NEXT"
dec 55; check "keeps holding in the middle" HOLD "$BL_NEXT"
dec 51; check "keeps holding just above START" HOLD "$BL_NEXT"
dec 50; check "allows at START" ALLOW "$BL_NEXT"
dec 55; check "keeps allowing in the middle" ALLOW "$BL_NEXT"

# 2. overrides: no external power, and the low-battery floor, beat everything
dec 80 300 0; check "no external power allows" ALLOW "$BL_NEXT"
dec 70; dec 20 450; check "floor allows even when hot" ALLOW "$BL_NEXT"

# 3. thermal pause latches until TEMP_RESUME, then falls back to the level rule
bl_defaults; BL_SOC=ALLOW BL_THERMAL=0
dec 55 410; check "pauses above TEMP_MAX" HOLD "$BL_NEXT"
dec 55 390; check "stays paused between the temperatures" HOLD "$BL_NEXT"
dec 55 380; check "resumes at TEMP_RESUME" ALLOW "$BL_NEXT"

# 4. config validation
bl_defaults; STOP=50 START=60; bl_validate; check "START >= STOP is rejected" 1 $?
bl_defaults; STOP=101;         bl_validate; check "STOP above 100 is rejected" 1 $?
bl_defaults; POLL=abc;         bl_validate; check "non-numeric value is rejected" 1 $?
bl_defaults; bl_validate;      check "defaults are valid" 0 $?

# 5. drain guard trips only after the grace period, only while holding
bl_defaults
FAKE_NOW=100; bl_now() { echo "$FAKE_NOW"; }
BL_ONLINE=1 BL_STATUS=Discharging BL_CUR=-200000 BL_DRAIN_SINCE=
bl_guard 1;                         check "drain starts the clock" 0 $?
FAKE_NOW=130; bl_guard 1;           check "inside the grace period" 0 $?
FAKE_NOW=161; bl_guard 1;           check "after the grace period" 1 $?
BL_STATUS=Charging BL_CUR=500000; bl_guard 1; check "recovery clears the clock" 0 $?
check "clock reset" "" "$BL_DRAIN_SINCE"
BL_STATUS=Discharging BL_CUR=-305 BL_DRAIN_SINCE=; FAKE_NOW=1000; bl_guard 1; FAKE_NOW=2000; bl_guard 1
check "idle battery reported as Discharging is not a drain" 0 $?
BL_STATUS=Discharging BL_CUR=-200000 BL_DRAIN_SINCE=; FAKE_NOW=1000; bl_guard 0
check "not holding never trips" 0 $?

# 6. end to end through cmd/battery-limit with the behaviour backend (root and logger faked)
mkdir -p "$T/bin"
printf '#!/bin/sh\necho 0\n' > "$T/bin/id"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/logger"
chmod +x "$T/bin/id" "$T/bin/logger"
run_once() { PATH="$T/bin:$PATH" sh "$PS_ROOT/cmd/battery-limit" run --once >/dev/null 2>&1; }
fixture 70 300 Charging 500000 1
run_once;                                       check "run holds above STOP" inhibit-charge "$(cat "$CHG/charge_behaviour")"
set_bat 45 300 "Not charging" 0 1; run_once;    check "run allows below START" auto "$(cat "$CHG/charge_behaviour")"
mkdir -p "$BL_STATE_DIR"; echo drain > "$BL_STATE_DIR/disabled"
set_bat 70 300 Charging 500000 1; printf '[auto] inhibit-charge\n' > "$CHG/charge_behaviour"
run_once;                                       check "locked limiter refuses to run" 1 $?
check "locked limiter does not touch charging" "[auto] inhibit-charge" "$(cat "$CHG/charge_behaviour")"
rm -f "$BL_STATE_DIR/disabled"

# 7. self-test verdicts against a stub backend that simulates the device
stub_backend() {
    BK_HW=0 BK_NOCONTROL=0 STUB_STATE=allow
    bk_available() { return 0; }
    bk_describe() { :; }
    bk_state() { printf '%s' "$STUB_STATE"; }
    bk_hold() {
        STUB_STATE=hold
        case "$SCENARIO" in
            drain)  set_bat "$CAP" 300 Discharging -300000 1 ;;
            nostop) : ;;
            *)      set_bat "$CAP" 300 "Not charging" 0 1 ;;
        esac
    }
    bk_allow() { STUB_STATE=allow; [ "$CAP" -lt 100 ] && set_bat "$CAP" 300 Charging 580000 1; return 0; }
}
selftest() {  # scenario cap initial-status initial-current
    SCENARIO=$1 CAP=$2; BL_BAT=; stub_backend
    set_bat "$2" 300 "$3" "$4" 1
    bl_selftest >/dev/null 2>&1
}
selftest stops 70 Charging 580000;  check "self-test PASS when charging stops and resumes" 0 $?
selftest drain 70 Charging 580000;  check "self-test FAIL when the battery drains" 1 $?
selftest nostop 70 Charging 580000; check "self-test FAIL when charging does not stop" 1 $?
selftest stops 100 Full 0;          check "self-test PARTIAL when the battery is full" 3 $?
set_bat 70 300 Charging 580000 0; SCENARIO=stops CAP=70; stub_backend; bl_selftest >/dev/null 2>&1
check "self-test FAIL without external power" 1 $?

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
