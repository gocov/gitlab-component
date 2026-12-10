# gocov coverage upload — GitLab CI/CD component

Upload test coverage to [gocov](https://app.gocov.dev) from GitLab CI —
Go, JavaScript/TypeScript, Java/Kotlin, Python, PHP, Ruby, .NET, Swift and
[more](https://docs.gocov.dev/languages/): diff coverage on merge requests,
commit statuses, a coverage gate and a README badge, on the hosted service
or your own server. With a token, or with none at all.

Full documentation: [docs.gocov.dev](https://docs.gocov.dev) — in
particular [GitLab CI](https://docs.gocov.dev/gitlab-ci/), [the coverage
gate](https://docs.gocov.dev/coverage-gate/) and
[parts](https://docs.gocov.dev/parts/) for split builds.

## Quickstart

```yaml
include:
  - component: gitlab.com/gocov/gocov/upload@1
    inputs:
      files: coverage.out
      needs: [test]

test:
  script: go test ./... -covermode=atomic -coverprofile=coverage.out
  artifacts:
    paths: [coverage.out]
```

Then either add `GOCOV_TOKEN` under **Settings → CI/CD → Variables**
(masked, **not** protected — protected variables never reach merge request
pipelines), holding your workspace's upload token from
[app.gocov.dev](https://app.gocov.dev), or add nothing: see
[Uploading without a token](#uploading-without-a-token).

Only the test command and `files` change for other languages —
[Languages & formats](https://docs.gocov.dev/languages/) lists what each
test tool writes.

The job downloads the pinned gocov CLI release for the runner's
architecture and verifies its sha256 against the release's
`checksums.txt`, so there is no toolchain to install. A download that
fails is tried again, four attempts in all, and one that never succeeds
fails the job with exit status 1, as a failed upload does. Project, commit,
branch and merge request iid are auto-detected, including the real head
SHA on merged-results pipelines.

## Inputs

| Input | Default | Usage |
|---|---|---|
| `files` | `coverage.out` | Coverage file(s) to upload, comma-separated, shell globs allowed (`coverage.out`, `cover/*.out`). They must be artifacts of the jobs in `needs`. Several files are sent as one upload and merged into one report, where a line any of them covers is covered, so they must share a format; a report in another format is a [separate include](#split-builds) with its own `part`. |
| `needs` | *(required)* | The job(s) that produced the files, e.g. `[test]`. The upload runs after them and downloads their artifacts. |
| `stage` | `test` | Stage of the upload job. |
| `job-name` | `gocov-upload` | Name of the upload job; change it when including the component more than once. |
| `server` | `https://app.gocov.dev` | gocov server URL. Override when self-hosting. |
| `part` | | Label for this upload when a commit's coverage is split across jobs; the server merges the parts for the same commit. See [parts](https://docs.gocov.dev/parts/). |
| `ignore` | | Glob patterns for files to leave out of the report, comma-separated (`cmd/preview/**,*_mock.go`). See [ignoring files](https://docs.gocov.dev/ignoring-files/). |
| `test-results` | | JUnit XML file(s) to upload as the commit's test results, from which gocov lists the slowest tests; comma-separated, shell globs allowed (`junit.xml`, `reports/*.xml`). They must be artifacts of the jobs in `needs`. They never fail the job. See [test results](#test-results). |
| `fail-on-gate` | `false` | Fail the job, with exit status 3, when the commit fails its [coverage gate](https://docs.gocov.dev/coverage-gate/). See [failing the job on the gate](#failing-the-job-on-the-gate). |
| `allow-failure` | `false` | Let the pipeline pass when the job fails: over a failed upload or, with `fail-on-gate`, a failed gate. |
| `version` | `v0.45.1` | gocov CLI release to install. The default is the one this component release was tested against. A version older than v0.42.0 uploads several files one at a time, each replacing the one before, so only the last one counts; the job warns when that happens. |
| `image` | `alpine:3.22` | Image for the upload job. Anything with a POSIX `sh`, `wget` or `curl`, and `sha256sum`. |

The token is never an input: the job reads `GOCOV_TOKEN` from the CI/CD
variables, so it stays masked and never appears in the pipeline definition.

## Uploading without a token

The job always declares an `id_tokens` entry named `GOCOV_ID_TOKEN` with
the gocov server as its audience. When no `GOCOV_TOKEN` variable exists,
the CLI sends that short-lived, signed OIDC token instead, and the server
verifies which project it came from — no secret to create, rotate or leak.

The project's workspace (its GitLab group) must be registered on gocov and
[connected](https://docs.gocov.dev/connecting/) to GitLab — the same
connection that posts the commit status and merge request note. The
project itself needs no setup: its first upload registers it. A pasted
`GOCOV_TOKEN` always takes precedence, and a rejected OIDC upload logs the
reason and exits 0 rather than failing the pipeline, unless
[`fail-on-gate`](#failing-the-job-on-the-gate) is on.

On a self-managed GitLab, the tokens are issued under your instance's URL;
the gocov operator has to trust that issuer — see
[self-hosting](https://docs.gocov.dev/self-hosting/).

## Failing the job on the gate

A commit that fails its
[coverage gate](https://docs.gocov.dev/coverage-gate/) is reported as
failing, and the upload job still passes. With `fail-on-gate` the job fails
too, so the gate stops the pipeline with no status check to set up in
GitLab:

```yaml
include:
  - component: gitlab.com/gocov/gocov/upload@1
    inputs:
      files: coverage.out
      needs: [test]
      fail-on-gate: true
```

The job then exits with status 3, where an upload that fails exits 1, a
refused OIDC upload included, since its gate went unchecked. That
difference lets the pipeline pass over an upload that did not land and
still stop on the gate: allow only exit code 1 on the job, under the name
it has in your pipeline, instead of setting `allow-failure`.

```yaml
gocov-upload:
  allow_failure:
    exit_codes: 1
```

Several files go up as one upload, and the gate judges the report they
merge into. In a
[split build](#split-builds) the gate is judged as each part arrives and
can fail until the last one lands, so set `fail-on-gate` only on a part
that uploads after the others. A `version` older than v0.38.0 exits 1 for a
failed gate, as for a failed upload, and one older than v0.40.0 still exits
0 for a refused OIDC upload.

## Split builds

Include the component once per part, each with its own job name. Reports
in different formats, Go and lcov say, are always separate parts: the
files of one include must share a format.

```yaml
include:
  - component: gitlab.com/gocov/gocov/upload@1
    inputs:
      job-name: gocov-upload-backend
      files: backend/coverage.out
      needs: [test-backend]
      part: backend
  - component: gitlab.com/gocov/gocov/upload@1
    inputs:
      job-name: gocov-upload-frontend
      files: frontend/coverage/lcov.info
      needs: [test-frontend]
      part: frontend
```

A part whose job runs only on some changes (`rules: changes:`) is missing
from the commits that skip it, and their total leaves it out. List that part
under **Carried parts** in the repository's gocov settings, and those commits
take it from the last upload that measured it instead — see
[Carrying a part forward](https://docs.gocov.dev/parts/#carrying-a-part-forward).

## Test results

gocov also lists each branch's slowest tests, from the JUnit XML reports
your test job writes. Name them in `test-results`, as artifacts of the
jobs in `needs` like the coverage files:

```yaml
include:
  - component: gitlab.com/gocov/gocov/upload@1
    inputs:
      files: coverage.out
      test-results: junit.xml
      needs: [test]

test:
  script: go run gotest.tools/gotestsum@v1.13.0 --junitfile junit.xml -- -covermode=atomic -coverprofile=coverage.out ./...
  artifacts:
    paths: [coverage.out, junit.xml]
```

The reports go up in one upload after the coverage, whatever came of it,
with the same token or OIDC identity and the same `part`. They never fail
the job: a pattern that matches nothing, a `version` without
`gocov upload-tests` or a failed upload is only a warning in the job's
log, and the job exits as it would have without them. See
[slowest tests](https://docs.gocov.dev/test-results/) for how each test
runner writes JUnit XML.

## Self-hosting

```yaml
include:
  - component: gitlab.com/gocov/gocov/upload@1
    inputs:
      files: coverage.out
      needs: [test]
      server: https://gocov.example.com
```

A self-managed GitLab cannot include components from gitlab.com's catalog
directly; either mirror this project into your instance and include it from
there, or use the plain download recipe in
[GitLab CI](https://docs.gocov.dev/gitlab-ci/).

## Versioning

`@1` follows the newest 1.x release; `@1.0.0` pins one. Each release of
this component installs one gocov CLI release (the `version` default);
[CHANGELOG.md](CHANGELOG.md) says which. The source of truth is
[github.com/gocov/gitlab-component](https://github.com/gocov/gitlab-component),
mirrored to gitlab.com/gocov/gocov, where the CI/CD Catalog entry lives.

## License

MIT — see [LICENSE](LICENSE).
