#!/usr/bin/env bash
# Runs a metric or guard command several times and reports the measured values as one JSON line.
#
# Shell counterpart of Invoke-Experiment.ps1, for hosts without PowerShell. It takes the same options and
# prints the same fields. The command runs with `bash -c`, each run limited by --timeout, and every run's
# output (stdout and stderr) is appended to --log.
#
# Metric mode (default): a run's metric is the last number inside the last match of --pattern (POSIX ERE)
# in its stdout, or in its stderr when stdout has no match (the PowerShell meter's rule too). Guard mode (--guard): no metric; a run passes when it exits 0.
#
# Exit 0: every run exited 0 and, in metric mode, produced a metric. Exit 1: at least one run failed,
# timed out, or produced no metric; the JSON still reports what was measured. Exit 2: invalid arguments
# or a missing tool; nothing ran.
#
# Requires bash, GNU coreutils (timeout, date with %N, sort -g), grep -E, and awk.

set -uo pipefail

# The meter's own grep, sort, and awk run under the C locale (stable regex classes and a '.' decimal
# point); the measured command keeps the caller's locale, as it would when run by hand.

ScriptName=$(basename "$0")

usage() {
    cat <<EOF
Usage: $ScriptName --command CMD --log FILE (--pattern ERE | --guard) [options]

Options:
  --command CMD     Command to run with bash -c
  --pattern ERE     Metric mode: text holding the metric, such as 'mean: [0-9.]+'
  --guard           Pass/fail mode: success is exit code 0; no --pattern
  --runs N          Runs, 1-100 (default 5 in metric mode, 1 in guard mode)
  --timeout S       Per-run limit in seconds, 1-86400 (default 600)
  --log FILE        Receives every run's output; replaced on each call
  -h, --help        Show this help
EOF
}

usage_error() {
    printf '%s: %s\n' "$ScriptName" "$1" >&2
    exit 2
}

json_string() {
    # Escape backslashes, double quotes, and tabs for a JSON string value.
    printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g')"
}

Command=''
Pattern=''
Guard=0
Runs=''
Timeout=600
LogPath=''

while [ $# -gt 0 ]; do
    case "$1" in
        --command) [ $# -ge 2 ] || usage_error '--command needs a value.'; Command=$2; shift 2 ;;
        --pattern) [ $# -ge 2 ] || usage_error '--pattern needs a value.'; Pattern=$2; shift 2 ;;
        --guard) Guard=1; shift ;;
        --runs) [ $# -ge 2 ] || usage_error '--runs needs a value.'; Runs=$2; shift 2 ;;
        --timeout) [ $# -ge 2 ] || usage_error '--timeout needs a value.'; Timeout=$2; shift 2 ;;
        --log) [ $# -ge 2 ] || usage_error '--log needs a value.'; LogPath=$2; shift 2 ;;
        -h | --help) usage; exit 0 ;;
        *) usage_error "unknown option: $1" ;;
    esac
done

# Validate everything before running anything, so a bad call never half-runs.
[ -n "$Command" ] || usage_error '--command is required.'
[ -n "$LogPath" ] || usage_error '--log is required.'
if [ "$Guard" -eq 1 ]; then
    [ -z "$Pattern" ] || usage_error '--pattern is not used with --guard.'
else
    [ -n "$Pattern" ] || usage_error '--pattern is required in metric mode (or pass --guard).'
    printf '' | LC_ALL=C grep -E -- "$Pattern" >/dev/null 2>&1
    [ $? -ne 2 ] || usage_error "--pattern is not a valid extended regular expression: $Pattern"
fi
case "$Runs" in *[!0-9]*) usage_error '--runs must be a whole number.' ;; esac
case "$Timeout" in '' | *[!0-9]*) usage_error '--timeout must be a whole number.' ;; esac
{ [ "${#Runs}" -le 3 ] && [ "${#Timeout}" -le 5 ]; } || usage_error '--runs or --timeout is out of range.'
# An omitted --runs means the default; an explicit 0 is out of range below.
if [ -z "$Runs" ]; then
    if [ "$Guard" -eq 1 ]; then Runs=1; else Runs=5; fi
fi
# Read both as decimal: bash arithmetic would read a leading zero (08, 010) as octal.
Runs=$((10#$Runs))
Timeout=$((10#$Timeout))
{ [ "$Runs" -ge 1 ] && [ "$Runs" -le 100 ]; } || usage_error '--runs must be between 1 and 100.'
{ [ "$Timeout" -ge 1 ] && [ "$Timeout" -le 86400 ]; } || usage_error '--timeout must be between 1 and 86400.'
command -v timeout >/dev/null 2>&1 || usage_error 'timeout (GNU coreutils) is required.'
command -v awk >/dev/null 2>&1 || usage_error 'awk is required.'

mkdir -p -- "$(dirname -- "$LogPath")" || usage_error "cannot create the folder for $LogPath"
printf '# %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$Command" >"$LogPath" || usage_error "cannot write $LogPath"
LogFull=$(cd -- "$(dirname -- "$LogPath")" && pwd)/$(basename -- "$LogPath")

RunOut=''
RunErr=''
TimeoutPid=''

# Stop what is left of the current run: timeout put itself and the command in a process group whose
# id is timeout's own pid, so one signal reaches every process the command started in that group.
stop_run() {
    if [ -n "$TimeoutPid" ]; then
        kill -KILL -- "-$TimeoutPid" 2>/dev/null || true
        wait "$TimeoutPid" 2>/dev/null || true
        TimeoutPid=''
    fi
}

cleanup() {
    stop_run
    rm -f -- "$RunOut" "$RunErr"
}

# A cancelled meter must not leave its command running: stop it, then exit with the usual signal code.
trap cleanup EXIT
trap 'cleanup; trap - EXIT; exit 130' INT
trap 'cleanup; trap - EXIT; exit 143' TERM
trap 'cleanup; trap - EXIT; exit 129' HUP

# The last nonempty match of the pattern in one file, or nothing. Carriage returns are dropped first so
# `$` anchors work on CRLF output, and -a keeps grep printing matches when the output holds a NUL byte.
last_match() {
    tr -d '\r' <"$1" | LC_ALL=C grep -a -oE -- "$Pattern" | tail -n 1
}

# The last number in a match, or nothing. A minus is a sign only when no letter, digit, or dot comes
# before it: "10-20ms" reads 20, not -20 (the PowerShell meter's rule).
number_in() {
    printf '%s\n' "$1" | LC_ALL=C awk '{
        t = $0; off = 0; last = ""
        while (match(substr(t, off + 1), /([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][-+]?[0-9]+)?/)) {
            start = off + RSTART
            num = substr(t, start, RLENGTH)
            if (substr(t, start - 1, 1) == "-" && (start == 2 || substr(t, start - 2, 1) !~ /[0-9A-Za-z.]/)) num = "-" num
            last = num
            off = start + RLENGTH - 1
        }
        if (last != "") print last
    }'
}

Values=()
Seconds=()
ExitCodes=()
Failures=0
TimedOut=0

for ((Index = 1; Index <= Runs; Index++)); do
    # Fresh files per run: a process the previous run left behind can never write into this run's output.
    rm -f -- "$RunOut" "$RunErr"
    RunOut=$(mktemp)
    RunErr=$(mktemp)
    Start=$(date +%s.%N)
    # </dev/null: a command that prompts gets end-of-input and fails instead of waiting for the timeout.
    timeout --kill-after=5 "$Timeout" bash -c "$Command" </dev/null >"$RunOut" 2>"$RunErr" &
    TimeoutPid=$!
    wait "$TimeoutPid"
    Code=$?
    # A run ends with its process group: a background child that outlived the command (or a descendant
    # that ignored SIGTERM after a timeout) is killed before the output is read or the next run starts.
    stop_run
    End=$(date +%s.%N)
    Elapsed=$(LC_ALL=C awk -v s="$Start" -v e="$End" 'BEGIN { printf "%.3f", e - s }')
    Seconds+=("$Elapsed")

    RunTimedOut=false
    # timeout exits 124 when it stopped the command and 137 when it had to kill it, but a command can
    # exit with those codes on its own (137 after the OOM killer), so the run must also have used the
    # whole time limit.
    if { [ "$Code" -eq 124 ] || [ "$Code" -eq 137 ]; } && LC_ALL=C awk -v e="$Elapsed" -v t="$Timeout" 'BEGIN { exit !(e >= t) }'; then
        RunTimedOut=true
        TimedOut=$((TimedOut + 1))
        Code=-1
    fi
    ExitCodes+=("$Code")

    Failed=0
    [ "$Code" -eq 0 ] || Failed=1
    Note=''
    if [ "$Failed" -eq 0 ] && [ "$Guard" -eq 0 ]; then
        # stdout first: a benchmark prints its result there; stderr is the fallback for tools such as `time`.
        # stderr only when stdout has no match at all: a match without a usable number is no metric.
        Match=$(last_match "$RunOut")
        [ -n "$Match" ] || Match=$(last_match "$RunErr")
        Raw=''
        [ -z "$Match" ] || Raw=$(number_in "$Match")
        Value=''
        [ -z "$Raw" ] || Value=$(LC_ALL=C awk -v v="$Raw" 'BEGIN { printf "%.15g", v + 0 }')
        # A number too large for a double prints as inf or nan: that is no measurement.
        case "$Value" in *[iI][nN][fF]* | *[nN][aA][nN]*) Value='' ;; esac
        if [ -z "$Value" ]; then
            Failed=1
            Note=' metric=not-found'
        else
            Values+=("$Value")
            Note=" metric=$Value"
        fi
    fi
    [ "$Failed" -eq 0 ] || Failures=$((Failures + 1))

    {
        printf '=== run %d/%d exit=%s timedOut=%s seconds=%s%s ===\n' "$Index" "$Runs" "$Code" "$RunTimedOut" "$Elapsed" "$Note"
        cat -- "$RunOut" "$RunErr"
    } >>"$LogPath"
done

join_numbers() {
    local IFS=,
    printf '[%s]' "$*"
}

Median=null
Min=null
Max=null
Spread=null
Relative=null
if [ "${#Values[@]}" -gt 0 ]; then
    read -r Median Min Max Spread Relative < <(printf '%s\n' "${Values[@]}" | LC_ALL=C sort -g | LC_ALL=C awk '
        { v[NR] = $1 }
        END {
            n = NR
            median = (n % 2 == 1) ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
            spread = v[n] - v[1]
            rel = (median != 0) ? sprintf("%.4f", spread / (median < 0 ? -median : median)) : "null"
            printf "%.15g %.15g %.15g %.15g %s\n", median, v[1], v[n], spread, rel
        }')
fi

Passed=true
[ "$Failures" -eq 0 ] || Passed=false
Mode=metric
[ "$Guard" -eq 0 ] || Mode=guard

printf '{"mode":"%s","runs":%d,"passed":%s,"values":%s,"median":%s,"min":%s,"max":%s,"spread":%s,"relativeSpread":%s,"seconds":%s,"failures":%d,"timedOut":%d,"exitCodes":%s,"log":%s}\n' \
    "$Mode" "$Runs" "$Passed" "$(join_numbers "${Values[@]+"${Values[@]}"}")" "$Median" "$Min" "$Max" "$Spread" "$Relative" \
    "$(join_numbers "${Seconds[@]}")" "$Failures" "$TimedOut" "$(join_numbers "${ExitCodes[@]}")" "$(json_string "$LogFull")"

[ "$Failures" -eq 0 ] || exit 1
exit 0
