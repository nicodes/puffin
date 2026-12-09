"""Measure Puffin's hello server against an axum server with the same route (a measurement, not a test).

    python benchmarks/run.py hello [--connections 32] [--secs 5] [--runs 5] [--idle 1000,10000] [--json FILE]

Builds examples/hello natively and benchmarks/reference (an axum server and a closed-loop HTTP/1.1 load generator that is independent
of both), then for each server reports, for a plaintext route (`/healthz`) and a JSON route (`/?who=bench`, a query extractor and a JSON response), requests per second and latency percentiles with the median of several runs (and the
range), the server's CPU time per request, and its resident memory with many idle connections beside an empty server. Linux
only; needs a C compiler, Cargo and `taskset` (the server and the load generator are pinned to separate cores when the machine
has at least 8). Never run it on a shared CI runner: write the machine and the date next to the numbers.
"""

import argparse
import json
import os
import platform
import shutil
import socket
import statistics
import subprocess
import sys
import time

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent.parent / "tools"))
from common import ARTIFACTS, EXE, ROOT, goose_binary, goose_env, run

REFERENCE = ROOT / "benchmarks" / "reference"
OUT = __import__("pathlib").Path(os.environ.get("PUFFIN_BENCH_OUT", str(ARTIFACTS)))
TARGET = OUT / "bench-target"


def build():
    OUT.mkdir(parents=True, exist_ok=True)
    puffin = OUT / f"puffin-hello{EXE}"
    run([goose_binary(), "build", "examples/hello/main.goose", "-o", puffin])
    env = dict(goose_env(), CARGO_TARGET_DIR=str(TARGET))
    run(["cargo", "build", "--release", "--manifest-path", REFERENCE / "Cargo.toml"], env=env)
    return puffin, TARGET / "release" / "axum-hello", TARGET / "release" / "loadgen"


def pinned(command, cores):
    return ["taskset", "-c", cores, *command] if cores and shutil.which("taskset") else list(command)


class Server:
    def __init__(self, name, command, port, core):
        self.name, self.port = name, port
        self.process = subprocess.Popen(pinned([*map(str, command), str(port)], core), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.time() + 30
        while True:
            try:
                socket.create_connection(("127.0.0.1", port), timeout=1).close()
                break
            except OSError:
                if time.time() > deadline:
                    raise SystemExit(f"{name} did not start")
                time.sleep(0.1)
        time.sleep(0.5)

    def cpu_seconds(self):
        with open(f"/proc/{self.process.pid}/stat") as handle:
            fields = handle.read().rsplit(")", 1)[1].split()
        return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")

    def rss_kib(self):
        with open(f"/proc/{self.process.pid}/status") as handle:
            for line in handle:
                if line.startswith("VmRSS:"):
                    return int(line.split()[1])
        return 0

    def stop(self):
        self.process.kill()
        self.process.wait()


def loadgen(binary, cores, *args):
    done = subprocess.run(pinned([str(binary), *map(str, args)], cores), capture_output=True, text=True, timeout=600)
    if done.returncode != 0:
        raise SystemExit(done.stderr)
    return json.loads(done.stdout)


def measure_load(server, gen, cores, connections, secs, runs, target):
    results = []
    cpu_before = server.cpu_seconds()
    for _ in range(runs):
        results.append(loadgen(gen, cores, server.port, connections, secs, target))
    cpu = server.cpu_seconds() - cpu_before
    served = sum(r["requests_per_second"] * secs for r in results)
    out = {"cpu_us_per_request": round(cpu * 1e6 / served, 2)}
    for key in ("requests_per_second", "p50_us", "p99_us", "p999_us"):
        values = [r[key] for r in results]
        out[key] = {"median": statistics.median(values), "min": min(values), "max": max(values)}
    return out


def measure_idle(server, gen, cores, counts):
    out = {"empty_rss_kib": server.rss_kib()}
    for count in counts:
        holder = subprocess.Popen(pinned([str(gen), str(server.port), "idle", str(count)], cores), stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        holder.stdout.readline()
        time.sleep(1.0)
        rss = server.rss_kib()
        out[str(count)] = {"rss_kib": rss, "bytes_per_connection": round((rss - out["empty_rss_kib"]) * 1024 / count)}
        holder.stdin.write("x")
        holder.stdin.close()
        holder.wait()
        time.sleep(1.0)
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--connections", type=int, default=32)
    parser.add_argument("--secs", type=int, default=5)
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--idle", default="1000,10000")
    parser.add_argument("--json")
    args = parser.parse_args()
    if sys.platform != "linux":
        raise SystemExit("the benchmark reads /proc and runs on Linux only")
    puffin, axum, gen = build()
    big = (os.cpu_count() or 1) >= 8
    server_core = os.environ.get("PUFFIN_BENCH_SERVER_CORE", "2" if big else "")
    load_cores = os.environ.get("PUFFIN_BENCH_LOAD_CORES", "4-5" if big else "")
    report = {"machine": f"{platform.platform()} {os.cpu_count()} logical CPUs", "date": time.strftime("%Y-%m-%d"), "servers": {}}
    for name, binary, port in (("puffin", puffin, 18701), ("axum", axum, 18702)):
        server = Server(name, [binary], port, server_core)
        try:
            entry = {"plaintext": measure_load(server, gen, load_cores, args.connections, args.secs, args.runs, "/healthz"),
                     "json": measure_load(server, gen, load_cores, args.connections, args.secs, args.runs, "/?who=bench")}
            entry["idle"] = measure_idle(server, gen, load_cores, [int(c) for c in args.idle.split(",") if c])
            report["servers"][name] = entry
        finally:
            server.stop()
    print(json.dumps(report, indent=2))
    if args.json:
        with open(args.json, "w") as handle:
            json.dump(report, handle, indent=2)


if __name__ == "__main__":
    main()
