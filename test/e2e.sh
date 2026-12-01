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
# To test a CLI that is not a GitHub release (yet), point GOCOV_E2E_CLI_DIR
# at a directory holding gocov-linux-amd64, gocov-linux-arm64 and their
# checksums.txt, and set GOCOV_E2E_CLI_VERSION to the version it prints:
#   GOCOV_E2E_CLI_DIR=../gocov/dist GOCOV_E2E_CLI_VERSION=v0.42.0 bash test/e2e.sh
# The fake server then serves that directory as the release, and the job
# script downloads and verifies the CLI from it instead of from GitHub.
set -euo pipefail

cd "$(dirname "$0")/.."
dir=$(mktemp -d "$PWD/e2e-scratch.XXXXXX")
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null; rm -rf "$dir"' EXIT
chmod 777 "$dir"

port=18765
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
# out come the pinned CLI and the default image.
read -r want image < <(python3 - "$dir" "$release" <<'PY'
import sys, yaml
spec, job = yaml.safe_load_all(open("templates/upload.yml"))
inputs = spec["spec"]["inputs"]
(body,) = job.values()
script, block = "\n".join(body["script"]) + "\n", "$[[ inputs.fail-on-gate ]]"
assert block in script, "the script no longer reads the fail-on-gate input"
if sys.argv[2]:
    github = "https://github.com/gocov/gocov/releases/download"
    assert github in script, "the script no longer downloads from " + github
    script = script.replace(github, sys.argv[2])
for value in "true", "false":
    with open(f"{sys.argv[1]}/job-{value}.sh", "w") as f:
        f.write(script.replace(block, value))
print(inputs["version"]["default"], inputs["image"]["default"])
PY
)
[ -z "$cli_dir" ] || want=$GOCOV_E2E_CLI_VERSION

python3 test/fake_server.py "$port" "$dir" ${cli_dir:+"$cli_dir"} &
server=$!
for _ in $(seq 1 50); do
  (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
  sleep 0.1
done

printf 'mode: atomic\nexample.com/m/a.go:1.1,3.2 1 1\n' >"$dir/coverage.out"

# job <exit status> <fail-on-gate> [<files>]: run the job script as a
# runner would, with the input true or false and the files input (by
# default coverage.out). It must exit with that status, after the CLI
# printed the fake server's answer, failed gate included, and say that
# fail-on-gate is on when it is and only then. The output is left in $out.
out=
job() {
  local rc=0 line said=false
  out=$(docker run --rm --network host \
    -e GOCOV_TOKEN=e2e-token -e GOCOV_SERVER="http://127.0.0.1:$port" \
    -e GOCOV_PART= -e GOCOV_IGNORE= -e GOCOV_FILES="${3:-coverage.out}" \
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

how="one upload per file, after the warning"
[ "$several" = false ] || how="as one upload"
echo "e2e passed: $want uploaded through the component's job script in $image; a failed gate fails the job only with fail-on-gate; several files went up $how"
