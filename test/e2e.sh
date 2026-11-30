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
set -euo pipefail

cd "$(dirname "$0")/.."
dir=$(mktemp -d "$PWD/e2e-scratch.XXXXXX")
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null; rm -rf "$dir"' EXIT
chmod 777 "$dir"

# One reading of the template: the job script goes to $dir/job-true.sh and
# $dir/job-false.sh, with the fail-on-gate input filled in each way, and out
# come the pinned CLI and the default image.
read -r want image < <(python3 - "$dir" <<'PY'
import sys, yaml
spec, job = yaml.safe_load_all(open("templates/upload.yml"))
inputs = spec["spec"]["inputs"]
(body,) = job.values()
script, block = "\n".join(body["script"]) + "\n", "$[[ inputs.fail-on-gate ]]"
assert block in script, "the script no longer reads the fail-on-gate input"
for value in "true", "false":
    with open(f"{sys.argv[1]}/job-{value}.sh", "w") as f:
        f.write(script.replace(block, value))
print(inputs["version"]["default"], inputs["image"]["default"])
PY
)

port=18765
python3 test/fake_server.py "$port" "$dir" &
server=$!
for _ in $(seq 1 50); do
  (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
  sleep 0.1
done

printf 'mode: atomic\nexample.com/m/a.go:1.1,3.2 1 1\n' >"$dir/coverage.out"

# job <exit status> <fail-on-gate>: run the job script as a runner would,
# with the input true or false. It must exit with that status, after the
# CLI printed the fake server's answer, failed gate included, and say that
# fail-on-gate is on when it is and only then.
job() {
  local rc=0 out line said=false
  out=$(docker run --rm --network host \
    -e GOCOV_TOKEN=e2e-token -e GOCOV_SERVER="http://127.0.0.1:$port" \
    -e GOCOV_PART= -e GOCOV_IGNORE= -e GOCOV_FILES=coverage.out \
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

echo "e2e passed: $want uploaded through the component's job script in $image; a failed gate fails the job only with fail-on-gate"
