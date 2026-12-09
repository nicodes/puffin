"""Runs the benchmarks and writes benchmarks/results/<date>-v<version>.json (a measurement, not a test).

    python benchmarks/run.py [name ...]      names: hello, http (default: all)

Every benchmark pins its processes with taskset (PUFFIN_BENCH_CORES, default 0-4 for the load generator and servers), interleaves
the Puffin and axum programs inside each round and keeps the raw runs, the medians and the spread. Linux only; never part of
`mise run test`. The published numbers are the `baseline` flavor: Goose's C and the Rust reference both compiled for the
default x86-64 target. BENCH_NATIVE=1 adds a `native` flavor (-march=native, target-cpu=native on both sides).
"""

import datetime
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
NAMES = ("hello", "http")


def text(command):
    try:
        return subprocess.run(command, capture_output=True, text=True, cwd=ROOT).stdout.strip()
    except OSError:
        return ""


def flavor_env(flavor, base):
    """The environment of one build flavor. `baseline` (the published numbers) compiles Goose's generated C and the Rust
    reference for the default x86-64 target; `native` compiles both for this CPU. The system `cc` may itself be a Zig
    driver, which targets the native CPU unless told otherwise, so a small wrapper pins the flags on the C side."""
    env = dict(base)
    cc = shutil.which("cc") or "cc"
    zig = "zig-bootstrap" in text([cc, "--version"])
    wrapper = Path(tempfile.mkdtemp(prefix="puffin-bench-cc-")) / "cc"
    flags = "-march=native" if flavor == "native" else ("-target x86_64-linux-gnu -mcpu=x86_64" if zig else "-march=x86-64 -mtune=generic")
    wrapper.write_text(f'#!/bin/sh\nexec "{cc}" {flags} "$@"\n')
    wrapper.chmod(0o755)
    env["PATH"] = f"{wrapper.parent}{os.pathsep}{env['PATH']}"
    env["RUSTFLAGS"] = "-C target-cpu=native" if flavor == "native" else ""
    env["PUFFIN_BENCH_OUT"] = str(ROOT / ".artifacts" / f"bench-{flavor}")
    return env, f"Goose C through `cc {flags}`".replace("  ", " ") + f"; Rust RUSTFLAGS='{env['RUSTFLAGS']}'"


def version():
    match = re.search(r'puffin@v?(\d+\.\d+\.\d+)', (ROOT / "README.md").read_text(encoding="utf-8"))
    tag = text(["git", "describe", "--tags", "--abbrev=0"]).lstrip("v")
    return tag or (match.group(1) if match else "dev")


def main():
    wanted = sys.argv[1:] or list(NAMES)
    unknown = [name for name in wanted if name not in NAMES]
    if unknown:
        raise SystemExit(f"unknown benchmark {unknown}; choose from {', '.join(NAMES)}")
    cores = os.environ.get("PUFFIN_BENCH_CORES", "0-4")
    base = dict(os.environ, PUFFIN_BENCH_CORES=cores, PUFFIN_BENCH_SERVER_CORE=os.environ.get("PUFFIN_BENCH_SERVER_CORE", "0"),
                PUFFIN_BENCH_LOAD_CORES=os.environ.get("PUFFIN_BENCH_LOAD_CORES", "1-4"))
    flavors = ["baseline"] + (["native"] if os.environ.get("BENCH_NATIVE") == "1" else [])
    results = {
        "date": datetime.date.today().isoformat(),
        "machine": platform.processor() or platform.machine(),
        "os": platform.platform(),
        "kernel": platform.release(),
        "commit": text(["git", "rev-parse", "HEAD"]),
        "pinning": f"taskset: server on core {base['PUFFIN_BENCH_SERVER_CORE']}, load generator on cores {base['PUFFIN_BENCH_LOAD_CORES']} (CPUs 0-9 reserved for the run)",
        "build_flags": {},
        "baseline_binary": os.environ.get("PUFFIN_BENCH_BASELINE", ""),
        "compilers": {"cargo": text(["cargo", "--version"]), "cc": text(["cc", "--version"]).split("\n")[0]},
        "reference": {"axum": text(["grep", "-A1", 'name = "axum"', str(HERE / "reference" / "Cargo.lock")]).replace("\n", " ")},
        "benchmarks": {},
    }
    for name in wanted:
        results["benchmarks"][name] = {}
        for flavor in flavors:
            env, flags = flavor_env(flavor, base)
            results["build_flags"][flavor] = flags
            out = HERE / f".{name}-{flavor}.json"
            command = [sys.executable, "-I", str(HERE / f"{name}.py")]
            if name in ("hello", "http"):
                command += ["--json", str(out)]
            done = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True)
            sys.stdout.write(done.stdout)
            if done.returncode != 0:
                sys.stderr.write(done.stderr)
                raise SystemExit(f"{name} ({flavor}) failed")
            data = json.loads(out.read_text()) if out.exists() else {"output": done.stdout}
            if out.exists():
                out.unlink()
            results["benchmarks"][name][flavor] = data
    target = HERE / "results"
    target.mkdir(exist_ok=True)
    path = target / f"{results['date']}-v{version()}.json"
    path.write_text(json.dumps(results, indent=1), encoding="utf-8")
    print(f"wrote {path.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
