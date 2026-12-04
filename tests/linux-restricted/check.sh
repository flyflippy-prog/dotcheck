#!/bin/bash
set -euo pipefail

root=$(mktemp -d)
trap 'touch "$root/release"' EXIT
tool=/gate/dotcheck
result="$root/result.json"

fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }
expect_exit() {
    local expected=$1 actual=0
    shift
    "$@" > "$result" || actual=$?
    [[ $actual == "$expected" ]] || fail "expected exit $expected, got $actual"
}
field() { grep -Fq -- "$1" "$result" || fail "missing JSON field $1"; }
deny() {
    local mode=$1
    shift
    DOTCHECK_TEST_DENIAL="$mode" LD_PRELOAD=/gate/deny.so "$@"
}

if command -v dotnet >/dev/null || command -v pwsh >/dev/null ||
   [[ -d /usr/share/dotnet || -d /usr/lib/dotnet || -d /opt/microsoft/powershell ]]; then
    fail 'standalone image contains .NET or PowerShell'
fi
expect_exit 0 "$tool" --version -Json
field '"runtimeId":"linux-x64"'
expect_exit 0 "$tool" -Help -Json
field '"help":'
expect_exit 0 "$tool" -Path /gate/passed.trx -Json
field '"passed":1'
printf '%s\n' '{"schemaVersion":1,"event":"started","runId":"b7b76aa2-d987-43ad-94ed-2874a03158ac","startedUtc":"2026-01-01T00:00:00Z"}' > "$root/journal"
expect_exit 1 "$tool" -LastRun -JournalPath "$root/journal" -Json
field '"outcome":"unfinished"'
echo 'PASS restricted standalone CLI'

mkdir "$root/bin"
touch "$root/probe.csproj"
export MARKER="$root/started" RELEASE="$root/release"
cat > "$root/bin/dotnet" <<'SH'
#!/bin/bash
if [[ ${1:-} == --version ]]; then echo 11.0.100; exit; fi
echo "$$" > "$MARKER"
if [[ ${HOLD_CHILD:-} == yes ]]; then
    while [[ ! -e "$RELEASE" ]]; do sleep .05; done
fi
SH
chmod +x "$root/bin/dotnet"
export PATH="$root/bin:$PATH"
build=("$tool" -Build -Project "$root/probe.csproj" -Json)

check_clean_launch() {
    expect_exit 0 "${build[@]}"
    field '"outcome":"passed"'
    field '"processTreeCompleted":true'
    local child
    child=$(cat "$MARKER")
    [[ ! -e /proc/$child/stat ]] || fail 'owned child remains after PASS'
    rm -- "$MARKER"
}

check_clean_launch
while read -r mode reason; do
    expect_exit 2 deny "$mode" "${build[@]}" -TimeoutSeconds 10
    field "\"condition\":\"$reason\""
    field '"outcome":"runner_failed"'
    field '"processTreeCompleted":null'
    [[ ! -e $MARKER ]] || fail "$mode allowed native launch"
    check_clean_launch
    echo "PASS restricted startup denial $mode"
done <<'CASES'
wait4 owned_worker_waitpid_failed
wait4-eintr owned_worker_waitpid_failed
pidfd-open owned_worker_pidfd_open_failed
pidfd-signal owned_worker_pidfd_send_signal_failed
subreaper owned_worker_subreaper_failed
setsid owned_worker_setsid_failed
handshake-eof owned_worker_start_failed
CASES

HOLD_CHILD=yes expect_exit 124 deny late-sigkill "${build[@]}" -TimeoutSeconds 2
field '"outcome":"timeout"'
field '"processTreeCompleted":false'
child=$(cat "$MARKER")
[[ -e /proc/$child/stat ]] || fail 'late denial did not leave the controlled child alive'
expect_exit 2 "${build[@]}"
field '"condition":"build_outputs_busy"'
touch "$RELEASE"
for ((attempt=0; attempt<100; attempt++)); do
    code=0
    "${build[@]}" > "$result" || code=$?
    if [[ $code == 0 ]]; then
        field '"outcome":"passed"'
        field '"processTreeCompleted":true'
        [[ ! -e /proc/$child/stat ]] || fail 'cleanup lease released before the child was reaped'
        echo 'PASS restricted late SIGKILL denial and cleanup lease'
        exit 0
    fi
    [[ $code == 2 ]] || fail "unexpected exit while waiting for cleanup lease: $code"
    field '"condition":"build_outputs_busy"'
    sleep .05
done
fail 'cleanup lease was not released'
