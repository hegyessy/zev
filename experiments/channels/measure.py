"""Run one local control in a fresh Python process to collect child resource use."""
import argparse
import json
import resource
import subprocess
import sys
import time
from pathlib import Path

# Run in the checkout being measured, including when using a previous revision.
browser = ["deno", "run", "--config", "deno.json", "--frozen", "-A"]
native = ["deno", "run", "--allow-run=escript", "--allow-net=127.0.0.1"]
workloads = {
    "editor": browser + ["../../experiments/concurrency/http_bench.ts", "--sustained"],
    "dashboard": ["deno", "test", "--frozen", "-A", "../../experiments/commons/switch_test.ts"],
    "mixed": browser + ["../../experiments/commons/paced.ts"],
    "matched": native + ["experiments/channels/load.ts"],
    "channels-metrics": native + ["experiments/channels/load.ts", "--metrics"],
    "live-metrics": browser + ["../../experiments/channels/live_compare.ts", "--metrics"],
    "board": native + ["experiments/channels/load.ts", "--world", "0", "--board", "128",
                       "--writes", "60", "--seconds", "6", "--cards", "128", "--patch"],
    "game": native + ["experiments/channels/stream.ts", "768", "40", "1", "5"],
}
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("case", choices=workloads)
parser.add_argument("directory", type=Path)
args = parser.parse_args()
case = args.case
args.directory.mkdir(exist_ok=True, parents=True)
base = args.directory / case
start = time.monotonic()
with base.with_suffix(".log").open("x") as log:
    if case == "editor":
        with base.with_suffix(".vm").open("x") as samples:
            station = subprocess.Popen(["escript", "experiments/concurrency/run", "sample"],
                                       stdin=subprocess.PIPE, stdout=samples)
            try:
                time.sleep(1)
                if station.poll() is not None:
                    raise RuntimeError("Editor startup failed. Check the port and the .vm log.")
                subprocess.run(workloads[case], cwd="tools/browser", stdout=log, check=True)
            finally:
                station.communicate(b"\n", timeout=10)
    else:
        cwd = "tools/browser" if case in ("mixed", "dashboard", "live-metrics") else "."
        subprocess.run(workloads[case], cwd=cwd, stdout=log, check=True)

usage = resource.getrusage(resource.RUSAGE_CHILDREN)
print(json.dumps({
    "case": case, "user_s": usage.ru_utime, "sys_s": usage.ru_stime,
    "peak_rss": usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024),
    "wall_s": time.monotonic() - start,
}))
