#!/usr/bin/env python3
"""A stand-in for gocov's upload endpoints, for test/e2e.sh.

Answers POST /api/v1/upload the way the real server does on success
(201 + the JSON the CLI prints from) and writes what it received —
the Authorization header and every multipart field — to <out>/request.json,
and appends it as one line to <out>/requests.jsonl, so the test can assert
on what the pinned CLI actually sent and in how many requests. Repeated
fields (`ignore`, and `profiles`, which carries the files of an upload of
several) are kept as lists. The answer is always that of a commit failing
its coverage gate: an upload passes over that unless it was told to fail
on the gate, and the test runs both.

POST /api/v1/test-results, gocov's endpoint for JUnit XML, is recorded
the same way but apart, to <out>/test-results.json and appended to
<out>/test-results.jsonl, so that the coverage assertions never see it;
its repeated `reports` field is kept as a list. The answer is the real
server's: 201 with the commit, branch and part, and the cases, failures
(<failure> or <error>) and skips counted in the reports. While a file
<out>/test-results-status exists, the endpoint answers with the HTTP
status it holds and an error instead, after recording the request.

With a third and a fourth argument, GET /releases/download/<tag>/<file>
serves <file> from that directory when <tag> is the fourth argument,
standing in for a gocov/gocov GitHub release; any other tag is a release
that does not exist (404). Under /flaky/<n>/<run>/releases/download/...
the same release fails now and then, as GitHub's does: every file answers
its first <n> requests with HTTP 618, the status GitHub was seen sending,
and is served after that. <run> keeps the counts of one test run apart
from another's.

    fake_server.py <port> <out-dir> [<release-dir> <tag>]
"""
import email.parser
import email.policy
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

port, out = int(sys.argv[1]), sys.argv[2]
release, tag = (sys.argv[3], sys.argv[4]) if len(sys.argv) > 4 else (None, None)
requests = {}
REPEATED = {"ignore", "profiles", "reports"}


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path not in ("/api/v1/upload", "/api/v1/test-results"):
            self.send_error(404)
            return
        body = self.rfile.read(int(self.headers["Content-Length"]))
        msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
            b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + body)
        fields = {}
        for part in msg.iter_parts():
            name = part.get_param("name", header="content-disposition")
            value = part.get_payload(decode=True).decode()
            if name in REPEATED:
                fields.setdefault(name, []).append(value)
            else:
                fields[name] = value
        req = {"authorization": self.headers.get("Authorization", ""),
               "fields": fields}
        tests = self.path == "/api/v1/test-results"
        last, log = (("test-results.json", "test-results.jsonl") if tests
                     else ("request.json", "requests.jsonl"))
        with open(os.path.join(out, last), "w") as f:
            json.dump(req, f, indent=2)
        with open(os.path.join(out, log), "a") as f:
            f.write(json.dumps(req) + "\n")
        if tests:
            self.test_results(fields)
            return
        # `gate` is where the pinned CLI may still read the verdict from,
        # `gate_failed` where a newer one does; the real server sends both.
        answer = {"id": 1, "total_pct": 75.0, "covered_stmts": 3,
                  "total_stmts": 4, "build_status": "posted",
                  "gate": "failed: total coverage 75% is below the minimum 90%",
                  "gate_failed": True}
        # Like the real server, say how many files were merged, when more
        # than one was sent.
        files = len(fields.get("profiles", [])) + ("profile" in fields)
        if files > 1:
            answer["files"] = files
        self.reply(201, answer)

    def test_results(self, fields):
        try:
            with open(os.path.join(out, "test-results-status")) as f:
                status = int(f.read())
        except FileNotFoundError:
            status = 201
        if status != 201:
            self.reply(status, {"error": "the fake server refuses test results"})
            return
        reports = "".join(fields.get("reports", []))
        self.reply(201, {"commit": fields.get("commit", ""),
                         "branch": fields.get("branch", ""),
                         "part": fields.get("part") or "default",
                         "cases": reports.count("<testcase"),
                         "failed": reports.count("<failure") + reports.count("<error"),
                         "skipped": reports.count("<skipped")})

    def reply(self, status, answer):
        resp = json.dumps(answer).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)

    def do_GET(self):
        path, fails = self.path, 0
        if path.startswith("/flaky/"):
            _, _, n, _, rest = (path.split("/", 4) + ["", ""])[:5]
            path, fails = "/" + rest, int(n) if n.isdigit() else 0
        prefix = "/releases/download/"
        got_tag, _, name = path[len(prefix):].partition("/")
        if release is None or not path.startswith(prefix) or got_tag != tag \
                or name in ("", ".", "..") or "/" in name \
                or not os.path.isfile(os.path.join(release, name)):
            self.send_error(404)
            return
        requests[self.path] = requests.get(self.path, 0) + 1
        if requests[self.path] <= fails:
            self.send_error(618, "Flaky")
            return
        with open(os.path.join(release, name), "rb") as f:
            body = f.read()
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


HTTPServer(("127.0.0.1", port), Handler).serve_forever()
