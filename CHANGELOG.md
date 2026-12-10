# Changelog

Changes merged since the last release wait under `## Unreleased`; the
next release moves them under its version.

## 1.33.0

- Install gocov CLI v0.45.1 (was v0.45.0).

## 1.32.0

- Install gocov CLI v0.45.0 (was v0.44.0).
- Add the test-results input: JUnit XML files, uploaded after the coverage
  (`gocov upload-tests`) with the same credentials and part, from which
  gocov lists each branch's slowest tests. It never fails the job; with a
  `version` whose CLI lacks the command, the job warns and goes on.

## 1.31.0

- Install gocov CLI v0.44.0 (was v0.43.0).

## 1.30.0

- Install gocov CLI v0.43.0 (was v0.42.0).
- The CLI download is tried up to four times, a few seconds apart,
  whatever the failure; it was tried once. When every attempt fails the
  job names the file, the release and the URL and exits 1, where a failed
  curl used to end it with curl's own status.

## 1.29.0

- Install gocov CLI v0.42.0 (was v0.41.0).
- Several files in one job are now one upload, merged into one report: a
  line any of them covers is covered. Each used to be its own upload,
  replacing the one before, so only the last file counted. The files must
  share a format; a report in another format is a separate include with
  its own part.
- With a `version` older than v0.42.0 the files still go up one at a time,
  and the job warns that only the last one counts.

## 1.28.0

- Install gocov CLI v0.41.0 (was v0.40.0).

## 1.27.0

- Install gocov CLI v0.40.0 (was v0.39.0).
- With fail-on-gate on, an OIDC upload the server refuses now makes the job
  exit 1, where it passed: its gate went unchecked.
- A CI/CD variable named GOCOV_FAIL_ON_GATE no longer overrides the
  fail-on-gate input.
- The job's log says when fail-on-gate is on.

## 1.26.0

- Install gocov CLI v0.39.0 (was v0.38.0).
- Add the fail-on-gate input: fail the job, with exit status 3, when the
  commit fails its coverage gate.

## 1.25.0

- Install gocov CLI v0.38.0 (was v0.37.0).

## 1.24.0

- Install gocov CLI v0.37.0 (was v0.36.0).

## 1.23.0

- Install gocov CLI v0.36.0 (was v0.35.0).

## 1.22.0

- Install gocov CLI v0.35.0 (was v0.34.0).

## 1.21.0

- Install gocov CLI v0.34.0 (was v0.33.0).

## 1.20.0

- Install gocov CLI v0.33.0 (was v0.32.0).

## 1.19.0

- Install gocov CLI v0.32.0 (was v0.31.0).

## 1.18.0

- Install gocov CLI v0.31.0 (was v0.30.1).

## 1.17.0

- Install gocov CLI v0.30.1 (was v0.30.0).

## 1.16.0

- Install gocov CLI v0.30.0 (was v0.29.0).

## 1.15.0

- Install gocov CLI v0.29.0 (was v0.28.0).

## 1.14.0

- Install gocov CLI v0.28.0 (was v0.27.5).

## 1.13.0

- Install gocov CLI v0.27.5 (was v0.27.4).

## 1.12.0

- Install gocov CLI v0.27.4 (was v0.27.3).

## 1.11.0

- Install gocov CLI v0.27.3 (was v0.27.2).

## 1.10.0

- Install gocov CLI v0.27.2 (was v0.27.1).

## 1.9.0

- Install gocov CLI v0.27.1 (was v0.27.0).

## 1.8.0

- Install gocov CLI v0.27.0 (was v0.26.4).

## 1.7.0

- Install gocov CLI v0.26.4 (was v0.26.3).

## 1.6.0

- Install gocov CLI v0.26.3 (was v0.26.2).

## 1.5.0

- Install gocov CLI v0.26.2 (was v0.26.1).

## 1.4.0

- Install gocov CLI v0.26.1 (was v0.26.0).

## 1.3.0

- Install gocov CLI v0.26.0 (was v0.25.0).

## 1.2.0

- Install gocov CLI v0.25.0 (was v0.24.0).

## 1.1.0

- Install gocov CLI v0.24.0 (was v0.23.0).

## 1.0.0

- First release: the `upload` component, installing gocov CLI v0.23.0.
