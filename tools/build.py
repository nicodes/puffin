"""Build every Puffin example as a native executable, in release and debug, and smoke-test the hello server.

The platform files must exist (`mise run setup`). Executables land in .artifacts/build/<mode>/. The hello server is started
on a free port and asked for `/healthz` over a real socket.
"""

import shutil
import socket
import subprocess
import sys
import time

from common import ARTIFACTS, EXE, ROOT, goose_binary, goose_env, run

EXAMPLES = ("hello", "json_api", "auth", "timeouts", "shutdown", "leaderboard")
OUTPUT = ARTIFACTS / "build"


def smoke(binary):
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    server = subprocess.Popen([str(binary), str(port)], cwd=ROOT, env=goose_env(), stdout=subprocess.DEVNULL)
    try:
        deadline = time.time() + 30
        while True:
            try:
                connection = socket.create_connection(("127.0.0.1", port), timeout=1)
                break
            except OSError:
                if time.time() > deadline or server.poll() is not None:
                    raise SystemExit(f"{binary.name} did not start")
                time.sleep(0.1)
        with connection:
            connection.sendall(b"GET /healthz HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            data = b""
            while chunk := connection.recv(4096):
                data += chunk
        if not data.startswith(b"HTTP/1.1 200") or not data.endswith(b"ok"):
            raise SystemExit(f"{binary.name} answered unexpectedly: {data!r}")
    finally:
        server.terminate()
        server.wait(timeout=10)


def main():
    goose = goose_binary()
    shutil.rmtree(OUTPUT, ignore_errors=True)
    for mode, flags in (("release", []), ("debug", ["--debug"])):
        (OUTPUT / mode).mkdir(parents=True)
        for example in EXAMPLES:
            binary = OUTPUT / mode / f"puffin-{example}{EXE}"
            run([goose, "build", *flags, f"examples/{example}/main.goose", "-o", binary])
        smoke(OUTPUT / mode / f"puffin-hello{EXE}")
    print(f"Built {len(EXAMPLES)} examples in release and debug in {OUTPUT} and smoke-tested hello")


if __name__ == "__main__":
    sys.exit(main())
