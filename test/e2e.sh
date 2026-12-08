#!/usr/bin/env bash
# End-to-end test for the component's job script with the CLI it pins:
#   bash test/e2e.sh
# Runs the template's script in the default image the way a GitLab runner
# would, changed only as GitLab changes it, by filling in the fail-on-gate
# input — the pinned release is downloaded and checksum-verified — and
# uploads a real profile to test/fake_server.py.
# The test then checks what arrived: the token, the project and commit the
# CLI detected from the GitLab environment, and the uploader naming exactly
# the release the template pins. The server answers that the commit failed
# its gate, which the job only reports; run again with fail-on-gate, it
# must exit 3. Offline apart from the download, and secret-free, so it
# gates the bump PRs a gocov release opens here; the GitLab pipeline on the
# mirror remains the test of the include itself.
#
# Then several files, one of them matched by a glob, in the way the
# pinned CLI takes them: from v0.42.0 on in one upload, the files under
# repeated `profiles` fields; before that one upload per file, after a
# warning that only the last one counts. Either way the test passes
# unchanged when a bump PR moves the pin across v0.42.0.
#
# Then test results: JUnit XML files, matched by a glob, go up after the
# coverage in one `gocov upload-tests`, to a test-results endpoint the
# fake server keeps apart, and never change the job's exit status — not
# with a failed gate, nor when the server refuses them. With no
# test-results input nothing is sent. A CLI without the command leaves
# only a warning instead; the test asks the CLI binary itself which it is,
# so it passes unchanged when a bump PR moves the pin to a CLI that has
# the command.
#
# To test a CLI that is not a GitHub release (yet), point GOCOV_E2E_CLI_DIR
# at a directory holding gocov-linux-amd64, gocov-linux-arm64 and their
# checksums.txt, and set GOCOV_E2E_CLI_VERSION to the version it prints:
#   GOCOV_E2E_CLI_DIR=../gocov/dist GOCOV_E2E_CLI_VERSION=v0.42.0 bash test/e2e.sh
# The fake server then serves that directory as the release, and the job
# script downloads and verifies the CLI from it instead of from GitHub.
#
# Last, the download's retry, for real: the fake server serves the release
# (GOCOV_E2E_CLI_DIR, or else the pinned one, which the test fetches from
# GitHub itself) failing each file's first requests with HTTP 618, as
# GitHub's did, and the job must try again and go on to upload, with
# busybox wget in the default image and with curl in $curl_image. A release
# that does not exist must cost four attempts and end the job with exit
# status 1. The waits between attempts add about half a minute.
set -euo pipefail

cd "$(dirname "$0")/.."
dir=$(mktemp -d "$PWD/e2e-scratch.XXXXXX")
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null; rm -rf "$dir"' EXIT
chmod 777 "$dir"

port=18765
# An image with curl, so that the job script's curl side runs too.
curl_image=curlimages/curl:8.10.1
cli_dir=${GOCOV_E2E_CLI_DIR:-}
release=
if [ -n "$cli_dir" ]; then
  [ -n "${GOCOV_E2E_CLI_VERSION:-}" ] || {
    echo "GOCOV_E2E_CLI_DIR needs GOCOV_E2E_CLI_VERSION, the version the CLI prints" >&2; exit 1; }
  release="http://127.0.0.1:$port/releases/download"
fi

# One reading of the template: the job script goes to $dir/job-true.sh and
# $dir/job-false.sh, with the fail-on-gate input filled in each way (and,
# with GOCOV_E2E_CLI_DIR, the release URL pointed at the fake server), and
# to $dir/job-retry.sh with fail-on-gate off and the release URL read from
# $GOCOV_E2E_RELEASE; out come the pinned CLI and the default image.
read -r want image < <(python3 - "$dir" "$release" <<'PY'
import sys, yaml
spec, job = yaml.safe_load_all(open("templates/upload.yml"))
inputs = spec["spec"]["inputs"]
(body,) = job.values()
script, block = "\n".join(body["script"]) + "\n", "$[[ inputs.fail-on-gate ]]"
assert block in script, "the script no longer reads the fail-on-gate input"
github = "https://github.com/gocov/gocov/releases/download"
assert github in script, "the script no longer downloads from " + github
with open(f"{sys.argv[1]}/job-retry.sh", "w") as f:
    f.write(script.replace(github, "${GOCOV_E2E_RELEASE}").replace(block, "false"))
if sys.argv[2]:
    script = script.replace(github, sys.argv[2])
for value in "true", "false":
    with open(f"{sys.argv[1]}/job-{value}.sh", "w") as f:
        f.write(script.replace(block, value))
print(inputs["version"]["default"], inputs["image"]["default"])
PY
)
[ -z "$cli_dir" ] || want=$GOCOV_E2E_CLI_VERSION
release_dir=${cli_dir:-$dir/release}

python3 test/fake_server.py "$port" "$dir" "$release_dir" "$want" &
server=$!
for _ in $(seq 1 50); do
  (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
  sleep 0.1
done

printf 'mode: atomic\nexample.com/m/a.go:1.1,3.2 1 1\n' >"$dir/coverage.out"

# job <exit status> <fail-on-gate> [<files> [<test-results>]]: run the
# job script as a runner would, with the input true or false, the files
# input (by default coverage.out) and the test-results input (by default
# empty). It must exit with that status, after the CLI printed the fake
# server's answer, failed gate included, and say that fail-on-gate is on
# when it is and only then. With no test-results input it must neither
# send test results nor say a word about them. The output is left in $out,
# the test results the run sent in $dir/test-results.json(l).
out=
job() {
  local rc=0 line said=false
  rm -f "$dir/test-results.json" "$dir/test-results.jsonl"
  out=$(docker run --rm --network host \
    -e GOCOV_TOKEN=e2e-token -e GOCOV_SERVER="http://127.0.0.1:$port" \
    -e GOCOV_PART= -e GOCOV_IGNORE= -e GOCOV_FILES="${3:-coverage.out}" \
    -e GOCOV_TEST_RESULTS="${4:-}" \
    -e GOCOV_CLI_VERSION="$want" \
    -e GITLAB_CI=true \
    -e CI_PROJECT_PATH=gocov/e2e \
    -e CI_COMMIT_SHA=0123456789abcdef0123456789abcdef01234567 \
    -e CI_COMMIT_BRANCH=main \
    -v "$dir":/work -w /work "$image" sh "/work/job-$2.sh" 2>&1) || rc=$?
  printf '%s\n' "$out"
  [ "$rc" -eq "$1" ] || { echo "FAIL: the job script exited $rc, want $1"; exit 1; }
  for line in 'uploaded: 75.0% (3/4 statements)' \
    'gate: failed: total coverage 75% is below the minimum 90%'; do
    grep -qF -- "$line" <<<"$out" || { echo "FAIL: the output has no '$line'"; exit 1; }
  done
  if grep -q '^fail-on-gate: ' <<<"$out"; then said=true; fi
  [ "$said" = "$2" ] || {
    echo "FAIL: with fail-on-gate $2, the job said it was on: $said"; exit 1; }
  if [ -z "${4:-}" ]; then
    [ ! -e "$dir/test-results.jsonl" ] || {
      echo "FAIL: with no test-results input, the job sent test results"; exit 1; }
    ! grep -qi 'test.results' <<<"$out" || {
      echo "FAIL: with no test-results input, the job spoke of test results"; exit 1; }
  fi
}

echo "--- upload: the failed gate is reported, and the job passes"
job 0 false
python3 - "$dir/request.json" "$want" <<'PY'
import json, sys
req = json.load(open(sys.argv[1])); f = req["fields"]
checks = {
    "authorization": (req["authorization"], "Bearer e2e-token"),
    "repo": (f.get("repo"), "gocov/e2e"),
    "commit": (f.get("commit"), "0123456789abcdef0123456789abcdef01234567"),
    "branch": (f.get("branch"), "main"),
    "uploader": (f.get("uploader"), "gocov " + sys.argv[2]),
}
bad = [f"{k}: got {g!r}, want {w!r}" for k, (g, w) in checks.items() if g != w]
if "example.com/m/a.go" not in f.get("profile", ""):
    bad.append("profile: the coverage file did not arrive")
if bad:
    print("FAIL:\n  " + "\n  ".join(bad)); sys.exit(1)
PY

echo "--- the same upload with fail-on-gate: the job exits 3"
job 3 true

# has / lacks <text>: the last job's output does, or does not, hold the text.
has() { grep -qF -- "$1" <<<"$out" || { echo "FAIL: the output has no '$1'"; exit 1; }; }
lacks() { ! grep -qF -- "$1" <<<"$out" || { echo "FAIL: the output has '$1'"; exit 1; }; }

# Several files. The CLI takes them in one upload from v0.42.0 on; a pin
# that is not vX.Y.Z counts as new, as in the job script.
several=true
if [[ $want =~ ^v([0-9]+)\.([0-9]+)\.[0-9]+$ ]] &&
  ((BASH_REMATCH[1] == 0 && BASH_REMATCH[2] < 42)); then
  several=false
fi
mkdir -p "$dir/cover"
printf 'mode: atomic\nexample.com/m/b.go:1.1,3.2 1 1\n' >"$dir/cover/b.out"
files='coverage.out, cover/*.out, missing/*.out'
warning='uploads one file at a time'
for gate in false true; do
  rm -f "$dir/requests.jsonl"
  if [ "$gate" = false ]; then
    echo "--- several files ($files); $want sends them in one upload: $several"
    job 0 false "$files"
  else
    echo "--- the same files with fail-on-gate: the job exits 3"
    job 3 true "$files"
  fi
  has "warning: no files match 'missing/*.out'"
  if [ "$several" = true ]; then
    has 'uploading 2 files as one report: coverage.out cover/b.out'
    has 'merged 2 files into one report'
    lacks "$warning"
  else
    has "warning: gocov CLI $want $warning"
    has 'uploading coverage.out'
    has 'uploading cover/b.out'
    lacks 'merged 2 files'
  fi
  python3 - "$dir/requests.jsonl" "$several" <<'PY'
import json, sys
reqs = [json.loads(line) for line in open(sys.argv[1])]
a, b = "example.com/m/a.go", "example.com/m/b.go"
bad = []
if sys.argv[2] == "true":
    f = reqs[0]["fields"] if reqs else {}
    got = f.get("profiles", [])
    if len(reqs) != 1:
        bad.append(f"{len(reqs)} requests, want 1")
    if "profile" in f or len(got) != 2 or a not in got[0] or b not in got[1]:
        bad.append(f"want both files under profiles, got {f!r}")
else:
    if len(reqs) != 2:
        bad.append(f"{len(reqs)} requests, want one per file, 2")
    for req, want in zip(reqs, (a, b)):
        f = req["fields"]
        if "profiles" in f or want not in f.get("profile", ""):
            bad.append(f"want {want} alone under profile, got {f!r}")
if bad:
    print("FAIL:\n  " + "\n  ".join(bad)); sys.exit(1)
PY
done

# The CLI under test, which the test asks below whether it has `gocov
# upload-tests` and the fake release serves to the retry runs after that:
# GOCOV_E2E_CLI_DIR's, or else the pinned release, fetched from GitHub.
arch=$(docker run --rm "$image" uname -m)
case "$arch" in
  x86_64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) echo "FAIL: unexpected docker architecture $arch"; exit 1 ;;
esac
if [ -z "$cli_dir" ]; then
  echo "--- fetching the pinned $want from GitHub, for the fake release to serve"
  mkdir -p "$release_dir"
  for f in "gocov-linux-$arch" checksums.txt; do
    curl -fsSL --retry 3 --retry-all-errors -o "$release_dir/$f" \
      "https://github.com/gocov/gocov/releases/download/$want/$f"
  done
fi
[ -f "$release_dir/gocov-linux-$arch" ] || { echo "FAIL: no gocov-linux-$arch in $release_dir"; exit 1; }

# Test results. Whether the CLI has `gocov upload-tests` is asked of the
# binary itself, run in $image (a copy, since a download has no exec bit),
# rather than of the job script, whose own answer the cases check.
tests=false
if docker run --rm -v "$release_dir":/release:ro "$image" sh -c \
  'cp "/release/gocov-linux-$1" /tmp/gocov && chmod +x /tmp/gocov && /tmp/gocov upload-tests -h' \
  sh "$arch" >/dev/null 2>&1; then
  tests=true
fi
mkdir -p "$dir/junit"
cat >"$dir/junit/a.xml" <<'XML'
<testsuites><testsuite name="a" tests="2" failures="1">
<testcase classname="a" name="TestPass" time="0.5"></testcase>
<testcase classname="a" name="TestFail" time="1.5"><failure message="boom">boom</failure></testcase>
</testsuite></testsuites>
XML
cat >"$dir/junit/b.xml" <<'XML'
<testsuites><testsuite name="b" tests="1" skipped="1">
<testcase classname="b" name="TestSkip" time="0"><skipped message="later"></skipped></testcase>
</testsuite></testsuites>
XML
uploaded='uploaded test results for 0123456: 3 cases (1 failed, 1 skipped)'
old="warning: gocov CLI $want has no upload-tests command, so the test results were not uploaded"
# sent <n>: the last job sent <n> test-results uploads, 1 or 0; the one
# carries both reports, and the token, project, commit, branch and
# uploader the coverage upload does.
sent() {
  python3 - "$dir/test-results.json" "$dir/test-results.jsonl" "$1" "$want" <<'PY'
import json, os, sys
last, log, n, version = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
reqs = [json.loads(line) for line in open(log)] if os.path.exists(log) else []
bad = []
if len(reqs) != n:
    bad.append(f"{len(reqs)} test-results requests, want {n}")
if n == 0 and os.path.exists(last):
    bad.append("test-results.json exists, want no test results sent")
if n == 1 and os.path.exists(last):
    req = json.load(open(last)); f = req["fields"]
    checks = {
        "authorization": (req["authorization"], "Bearer e2e-token"),
        "repo": (f.get("repo"), "gocov/e2e"),
        "commit": (f.get("commit"), "0123456789abcdef0123456789abcdef01234567"),
        "branch": (f.get("branch"), "main"),
        "uploader": (f.get("uploader"), "gocov " + version),
    }
    bad += [f"{k}: got {g!r}, want {w!r}" for k, (g, w) in checks.items() if g != w]
    got = f.get("reports", [])
    if len(got) != 2 or "TestFail" not in got[0] or "TestSkip" not in got[1]:
        bad.append(f"want both reports, a.xml then b.xml, under reports, got {f!r}")
if bad:
    print("FAIL:\n  " + "\n  ".join(bad)); sys.exit(1)
PY
}

results='junit/*.xml, missing/*.xml'
echo "--- test results ($results); $want has gocov upload-tests: $tests"
job 0 false coverage.out "$results"
has "warning: no test-results files match 'missing/*.xml'"
if [ "$tests" = true ]; then
  has 'uploading test results: junit/a.xml junit/b.xml'
  has "$uploaded"
  lacks "$old"
  sent 1
else
  has "$old"
  lacks 'uploading test results'
  sent 0
fi

echo "--- the same with fail-on-gate: the test results fare the same, and the job exits 3"
job 3 true coverage.out 'junit/*.xml'
if [ "$tests" = true ]; then
  has "$uploaded"
  sent 1
else
  has "$old"
  sent 0
fi

echo "--- test results the server refuses: a warning, and the job still passes"
echo 500 >"$dir/test-results-status"
job 0 false coverage.out 'junit/*.xml'
rm "$dir/test-results-status"
if [ "$tests" = true ]; then
  has 'the fake server refuses test results'
  has 'warning: the test-results upload failed (see above); test results never fail the job'
  lacks "$uploaded"
  sent 1
else
  has "$old"
  sent 0
fi

# retry <image> <fails> <version> <status>: run the job script in <image>
# against the flaky release, every file failing its first <fails> requests,
# with GOCOV_CLI_VERSION <version>; it must exit with <status>. Each run
# counts its own requests. The output is left in $out.
runs=0
retry() {
  local rc=0
  runs=$((runs + 1))
  out=$(docker run --rm --network host \
    -e GOCOV_E2E_RELEASE="http://127.0.0.1:$port/flaky/$2/run$runs/releases/download" \
    -e GOCOV_TOKEN=e2e-token -e GOCOV_SERVER="http://127.0.0.1:$port" \
    -e GOCOV_PART= -e GOCOV_IGNORE= -e GOCOV_FILES=coverage.out \
    -e GOCOV_TEST_RESULTS= \
    -e GOCOV_CLI_VERSION="$3" \
    -e GITLAB_CI=true \
    -e CI_PROJECT_PATH=gocov/e2e \
    -e CI_COMMIT_SHA=0123456789abcdef0123456789abcdef01234567 \
    -e CI_COMMIT_BRANCH=main \
    -v "$dir":/work -w /work "$1" sh /work/job-retry.sh 2>&1) || rc=$?
  printf '%s\n' "$out"
  [ "$rc" -eq "$4" ] || { echo "FAIL: the job script exited $rc, want $4"; exit 1; }
}
# again <n>: the job said it was trying again exactly n times.
again() {
  local got
  got=$(grep -c '^gocov: the download failed, trying again in ' <<<"$out" || true)
  [ "$got" -eq "$1" ] || { echo "FAIL: the job tried again $got times, want $1"; exit 1; }
}

echo "--- a flaky release, busybox wget in $image: two failures per file, then the upload"
retry "$image" 2 "$want" 0
again 4
has 'trying again in 2s (attempt 2 of 4)'
has 'trying again in 4s (attempt 3 of 4)'
has ' 618'
has "gocov CLI $want installed"
has 'uploaded: 75.0% (3/4 statements)'

echo "--- the same with curl in $curl_image: one failure per file, then the upload"
retry "$curl_image" 1 "$want" 0
again 2
has 'curl: (22)'
has 'uploaded: 75.0% (3/4 statements)'

echo "--- a release that does not exist, with curl: four attempts, then exit 1"
retry "$curl_image" 0 v0.0.0-missing 1
again 3
has 'trying again in 6s (attempt 4 of 4)'
has "gocov: could not download gocov-linux-"
has " of gocov CLI release v0.0.0-missing in 4 attempts: http://127.0.0.1:$port/"
lacks 'installed'

how="one upload per file, after the warning"
[ "$several" = false ] || how="as one upload"
results="went up after the coverage, failed gate and refusal alike, never changing the exit status"
[ "$tests" = true ] || results="were left out with a warning by a CLI without gocov upload-tests, never changing the exit status"
echo "e2e passed: $want uploaded through the component's job script in $image; a failed gate fails the job only with fail-on-gate; several files went up $how; test results $results, and none were sent without the input; a flaky download was tried again, and a missing release failed the job with exit status 1 after four attempts"
