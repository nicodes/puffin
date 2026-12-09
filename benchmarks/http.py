"""Puffin against axum on a wider set of workloads (a measurement, not a test).

    python benchmarks/run.py http [--runs 5] [--secs 3] [--only plaintext,json] [--baseline PATH-TO-PUFFIN-BENCH] [--idle 1000,10000]

Builds benchmarks/server (Puffin) and benchmarks/reference (an axum server with the same routes, an independent load generator), then,
for every workload, runs each server in turn inside each round (interleaved) and prints the median of the runs with the
spread: requests per second with 32 closed-loop keep-alive connections, p50 and p99 latency, and the server's CPU time
per request. Workloads: plaintext, JSON, a 16-item JSON page, path and query extraction, routing among 64 routes (first and
last), keep-alive against a new connection per request, request bodies of 1 KiB, 16 KiB and 256 KiB, p99 at a fixed rate
(open loop), and resident memory per idle connection. --baseline adds a second Puffin binary (built from another commit) for
before and after. Linux only; the server runs on PUFFIN_BENCH_SERVER_CORE (default 2) and the load generator on
PUFFIN_BENCH_LOAD_CORES (default 3-4). Never run it on a shared CI runner: write the machine and the date next to the numbers.
"""

import argparse
import json
import os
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

WORKLOADS = [
    ("plaintext", ["--path", "/healthz"]),
    ("json", ["--path", "/hello?who=bench"]),
    ("json_page", ["--path", "/page"]),
    ("path", ["--path", "/users/12345/posts/678"]),
    ("query", ["--path", "/search?q=puffin+bench&page=7&limit=50"]),
    ("route_first", ["--path", "/api/v1/resource0/42"]),
    ("route_last", ["--path", "/api/v1/resource63/42"]),
    ("newconn", ["--path", "/healthz", "--newconn"]),
    ("body_1k", ["--method", "POST", "--path", "/upload", "--body", "1024"]),
    ("body_16k", ["--method", "POST", "--path", "/upload", "--body", "16384"]),
    ("body_256k", ["--method", "POST", "--path", "/upload", "--body", "262144"]),
    ("many_first", ["--path", "/many/s0/42"]),
    ("many_last", ["--path", "/many/s499/42"]),
    ("blob_4k", ["--path", "/blob/4"]),
    ("blob_16k", ["--path", "/blob/16"]),
    ("blob_256k", ["--path", "/blob/256"]),
    ("headers_16", ["--path", "/healthz", "--headers", "16"]),
    ("headers_32", ["--path", "/healthz", "--headers", "32"]),
    ("pipeline_4", ["--path", "/healthz", "--pipeline", "4"]),
    ("pipeline_16", ["--path", "/healthz", "--pipeline", "16"]),
    ("rate_10k", ["--path", "/hello?who=bench", "--rate", "10000"]),
    ("rate_20k", ["--path", "/hello?who=bench", "--rate", "20000"]),
    ("rate_30k", ["--path", "/hello?who=bench", "--rate", "30000"]),
]


def build():
    OUT.mkdir(parents=True, exist_ok=True)
    puffin = OUT / f"puffin-bench{EXE}"
    run([goose_binary(), "build", "benchmarks/server/main.goose", "-o", puffin])
    env = dict(goose_env(), CARGO_TARGET_DIR=str(TARGET))
    run(["cargo", "build", "--release", "--manifest-path", REFERENCE / "Cargo.toml"], env=env)
    return puffin, TARGET / "release" / "axum-bench", TARGET / "release" / "httpload"


def pinned(command, cores):
    return ["taskset", "-c", cores, *map(str, command)] if cores and shutil.which("taskset") else list(map(str, command))


class Server:
    def __init__(self, name, binary, port, core):
        self.name, self.port = name, port
        self.process = subprocess.Popen(pinned([binary, port], core), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.time() + 30
        while True:
            try:
                socket.create_connection(("127.0.0.1", port), timeout=1).close()
                break
            except OSError:
                if time.time() > deadline:
                    raise SystemExit(f"{name} did not start")
                time.sleep(0.1)
        time.sleep(0.3)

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


def load(gen, cores, port, conns, secs, extra):
    done = subprocess.run(pinned([gen, port, conns, secs, *extra], cores), capture_output=True, text=True, timeout=300)
    if done.returncode != 0:
        raise SystemExit(done.stderr)
    return json.loads(done.stdout)


def cell(values, fmt="{:.0f}"):
    return (fmt + " ({}-{})").format(statistics.median(values), fmt.format(min(values)), fmt.format(max(values)))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--secs", type=float, default=3)
    parser.add_argument("--conns", type=int, default=32)
    parser.add_argument("--only", default="")
    parser.add_argument("--baseline", default=os.environ.get("PUFFIN_BENCH_BASELINE"))
    parser.add_argument("--idle", default="1000,10000")
    parser.add_argument("--json")
    options = parser.parse_args()
    if sys.platform != "linux":
        raise SystemExit("the benchmark reads /proc and runs on Linux only")
    puffin, axum, gen = build()
    server_core = os.environ.get("PUFFIN_BENCH_SERVER_CORE", "2")
    load_cores = os.environ.get("PUFFIN_BENCH_LOAD_CORES", "3-4")
    programs = [("puffin", puffin, 18701), ("axum", axum, 18702)]
    if options.baseline:
        programs.insert(0, ("puffin-base", options.baseline, 18703))
    servers = {name: Server(name, binary, port, server_core) for name, binary, port in programs}
    wanted = set(filter(None, options.only.split(",")))
    report = {}
    try:
        print(f"{'workload':<14}{'metric':<10}" + "".join(f"{name:>26}" for name, _, _ in programs), flush=True)
        for label, extra in WORKLOADS:
            if wanted and label not in wanted and not (label.startswith("rate") and "rate" in wanted) and not (label.startswith("body") and "body" in wanted) and not (label.startswith("route") and "route" in wanted):
                continue
            rows = {name: {"rps": [], "p50": [], "p99": [], "cpu": [], "err": 0} for name, _, _ in programs}
            for _ in range(options.runs):
                for name, _, port in programs:
                    server = servers[name]
                    before = server.cpu_seconds()
                    result = load(gen, load_cores, port, options.conns, options.secs, extra)
                    cpu = server.cpu_seconds() - before
                    # A pipelined exchange sends `depth` requests and counts once: report requests, not exchanges.
                    depth = int(extra[extra.index("--pipeline") + 1]) if "--pipeline" in extra else 1
                    served = result["requests_per_second"] * depth * options.secs
                    rows[name]["rps"].append(result["requests_per_second"] * depth)
                    rows[name]["p50"].append(result["p50_us"])
                    rows[name]["p99"].append(result["p99_us"])
                    rows[name]["cpu"].append(cpu * 1e6 / max(served, 1))
                    rows[name]["err"] += result["errors"]
            report[label] = rows
            for metric, key, fmt in (("req/s", "rps", "{:.0f}"), ("p50 us", "p50", "{:.0f}"), ("p99 us", "p99", "{:.0f}"), ("cpu us/req", "cpu", "{:.1f}")):
                print(f"{label:<14}{metric:<10}" + "".join(f"{cell(rows[name][key], fmt):>26}" for name, _, _ in programs), flush=True)
            if any(rows[name]["err"] for name, _, _ in programs):
                print(f"{'':<14}{'errors':<10}" + "".join(f"{rows[name]['err']:>26}" for name, _, _ in programs), flush=True)
        if not wanted or "idle" in wanted:
            # A fresh server for every measurement: the arenas of a server that has carried load are already grown.
            for count in [int(c) for c in options.idle.split(",") if c]:
                cells = []
                for name, binary, port in programs:
                    values = []
                    for _ in range(3):
                        fresh = Server(name, binary, port + 100, server_core)
                        try:
                            empty = fresh.rss_kib()
                            holder = subprocess.Popen(pinned([gen, port + 100, "idle", count], load_cores), stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
                            holder.stdout.readline()
                            time.sleep(1.0)
                            values.append((fresh.rss_kib() - empty) * 1024 / count)
                            holder.stdin.write("x")
                            holder.stdin.close()
                            holder.wait()
                        finally:
                            fresh.stop()
                    cells.append(cell(values))
                print(f"{'idle ' + str(count):<14}{'bytes/conn':<10}" + "".join(f"{c:>26}" for c in cells), flush=True)
    finally:
        for server in servers.values():
            server.stop()
    if options.json:
        with open(options.json, "w", encoding="utf-8") as handle:
            json.dump(report, handle, indent=1)


if __name__ == "__main__":
    main()
