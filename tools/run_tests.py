"""Run Puffin's Goose test programs and compare their output with tests/expected/*.out.

    python tools/run_tests.py check         # type-check every example and test program
    python tools/run_tests.py unit          # parser, router and JSON units
    python tools/run_tests.py sim           # whole connections on Aukio's simulation backend
    python tools/run_tests.py integration   # the examples served over real loopback sockets
    python tools/run_tests.py security      # malformed and hostile input

Programs run in process (`goose run`). Set PUFFIN_UPDATE=1 to rewrite the expected files from the current output
(review the diff before committing it).
"""

import os
import socket
import subprocess
import sys
import time

from common import ROOT, goose_binary, goose_env

EXPECTED = ROOT / "tests" / "expected"
TIMEOUT = 180

UNIT = [("tests/unit/parser.goose", "unit_parser.out"), ("tests/unit/route.goose", "unit_route.out"), ("tests/unit/json.goose", "unit_json.out"), ("tests/unit/route_many.goose", "unit_route_many.out")]
SIM = [("tests/sim/main.goose", "sim.out")]
SECURITY = [("tests/security/main.goose", "security.out")]
CHECKED = [path for path, _ in UNIT + SIM + SECURITY] + [
    "tests/integration/main.goose",
    "examples/hello/main.goose", "examples/json_api/main.goose", "examples/auth/main.goose",
    "examples/timeouts/main.goose", "examples/shutdown/main.goose", "examples/leaderboard/main.goose", "benchmarks/server/main.goose",
]


def execute(command, **kwargs):
    return subprocess.run([str(part) for part in command], cwd=ROOT, env=goose_env(), capture_output=True, text=True,
                          timeout=TIMEOUT, **kwargs)


def compare(program, name):
    done = execute([goose_binary(), "run", program])
    if done.returncode != 0:
        print(f"FAIL {program}: exit {done.returncode}\n{done.stdout}{done.stderr}", file=sys.stderr)
        return False
    target = EXPECTED / name
    if os.environ.get("PUFFIN_UPDATE") == "1":
        target.parent.mkdir(exist_ok=True)
        target.write_text(done.stdout, encoding="utf-8", newline="\n")
    want = target.read_text(encoding="utf-8")
    if done.stdout != want:
        print(f"FAIL {program}: output differs from tests/expected/{name}", file=sys.stderr)
        import difflib
        sys.stderr.writelines(difflib.unified_diff(want.splitlines(True), done.stdout.splitlines(True), "expected", "actual"))
        return False
    print(f"ok {program}")
    return True


def check():
    ok = True
    for program in CHECKED:
        done = execute([goose_binary(), "check", program])
        if done.returncode != 0:
            print(f"FAIL check {program}\n{done.stdout}{done.stderr}", file=sys.stderr)
            ok = False
        else:
            print(f"ok check {program}")
    return ok


def integration():
    """Serve the leaderboard-shaped example on a real port and drive it with plain sockets."""
    port = 18000 + os.getpid() % 1000
    server = subprocess.Popen([str(goose_binary()), "run", "examples/leaderboard/main.goose", "--", str(port)], cwd=ROOT,
                              env=goose_env(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        deadline = time.time() + 120
        while True:
            try:
                socket.create_connection(("127.0.0.1", port), timeout=1).close()
                break
            except OSError:
                if time.time() > deadline or server.poll() is not None:
                    print("FAIL integration: the server did not start", file=sys.stderr)
                    return False
                time.sleep(0.2)
        results = []

        def talk(raw):
            with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
                s.sendall(raw)
                s.shutdown(socket.SHUT_WR)
                data = b""
                while True:
                    chunk = s.recv(65536)
                    if not chunk:
                        return data
                    data += chunk

        def status(raw):
            return talk(raw).split(b" ", 2)[1].decode()

        results.append(("healthz", status(b"GET /healthz HTTP/1.1\r\nHost: x\r\n\r\n"), "200"))
        results.append(("readyz", status(b"GET /readyz HTTP/1.1\r\nHost: x\r\n\r\n"), "200"))
        results.append(("missing", status(b"GET /nope HTTP/1.1\r\nHost: x\r\n\r\n"), "404"))
        results.append(("bad method", status(b"DELETE /boards/default HTTP/1.1\r\nHost: x\r\n\r\n"), "405"))
        results.append(("smuggling", status(b"POST /replays HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"), "400"))
        body = b'{"player":"ada","score":120,"replay":"AAAA"}'
        post = b"POST /replays HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n" % len(body) + body
        results.append(("post replay", status(post), "201"))
        boards = talk(b"GET /boards/default HTTP/1.1\r\nHost: x\r\n\r\n")
        results.append(("boards", boards.split(b" ", 2)[1].decode(), "200"))
        results.append(("boards body", "ada" if b'"ada"' in boards else "missing", "ada"))
        # keep-alive: two requests on one connection, then the connection stays open until closed
        pair = talk(b"GET /healthz HTTP/1.1\r\nHost: x\r\n\r\nGET /healthz HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        results.append(("pipelined", str(pair.count(b"HTTP/1.1 200")), "2"))
        ok = True
        for name, got, want in results:
            if got != want:
                print(f"FAIL integration {name}: got {got}, want {want}", file=sys.stderr)
                ok = False
            else:
                print(f"ok integration {name}")
        return ok
    finally:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()


def main(argv):
    if len(argv) != 2:
        raise SystemExit(__doc__)
    group = argv[1]
    if group == "check":
        ok = check()
    elif group == "unit":
        ok = all([compare(p, n) for p, n in UNIT])
    elif group == "sim":
        ok = all([compare(p, n) for p, n in SIM])
    elif group == "security":
        ok = all([compare(p, n) for p, n in SECURITY])
    elif group == "integration":
        ok = integration()
    else:
        raise SystemExit(__doc__)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
