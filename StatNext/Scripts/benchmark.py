#!/usr/bin/env python3
"""Automated performance & API benchmark for StatNext/build/Stat.app."""
import json
import os
import re
import subprocess
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "build/Stat.app"
EXE = APP / "Contents/MacOS/Stat"
STATCTL = APP / "Contents/MacOS/statctl"


def parse_footprint(output: str) -> str:
    m = re.search(r"Footprint:\s+([^\n(]+)", output)
    return m.group(1).strip() if m else "N/A"


def du_bytes(path: Path) -> int:
    total = 0
    if not path.exists():
        return 0
    for p in path.rglob("*"):
        if p.is_file():
            total += p.stat().st_size
    return total


def main():
    assert EXE.is_file(), f"Missing {EXE}; run Scripts/package-app.py first"
    port = 19108
    with tempfile.TemporaryDirectory(prefix="stat-bench-") as tmp:
        sock = str(Path(tmp) / "stat.sock")
        env = os.environ.copy()
        env.update({
            "STAT_TEST_HTTP_PORT": str(port),
            "STAT_TEST_SOCKET_PATH": sock,
            "STAT_SKIP_MIGRATION": "1",
        })
        proc = subprocess.Popen([str(EXE)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            # Wait for API readiness and collect several polling cycles (~12s)
            ready = False
            for _ in range(30):
                try:
                    with urllib.request.urlopen(f"http://127.0.0.1:{port}/v1/health", timeout=1) as r:
                        if r.status == 200:
                            ready = True
                            break
                except Exception:
                    time.sleep(0.25)
            assert ready, "API server did not become ready"

            # Warm up and let scheduler execute ~10 ticks
            time.sleep(10)

            pid = proc.pid
            ps_out = subprocess.check_output(["ps", "-o", "%cpu,rss,time", "-p", str(pid)], text=True).strip()
            fp_out = subprocess.check_output(["footprint", "-p", str(pid)], text=True, stderr=subprocess.STDOUT)
            leaks_out = subprocess.run(["leaks", "-quiet", str(pid)], text=True, capture_output=True)

            # Verify industry-standard endpoints
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/v1/snapshot", timeout=2) as r:
                snap = json.loads(r.read().decode())
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/metrics", timeout=2) as r:
                metrics_text = r.read().decode()
            req = urllib.request.Request(
                f"http://127.0.0.1:{port}/metrics",
                headers={"Accept": "application/openmetrics-text; version=1.0.0"},
            )
            with urllib.request.urlopen(req, timeout=2) as r:
                om_text = r.read().decode()
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/v1/otlp/metrics", timeout=2) as r:
                otlp = json.loads(r.read().decode())
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/openapi.json", timeout=2) as r:
                openapi = json.loads(r.read().decode())

            # Verify statctl via Unix domain socket
            ctl_snap = subprocess.check_output([str(STATCTL), "--socket", sock, "snapshot", "--module", "cpu"], text=True)
            ctl_metrics = subprocess.check_output([str(STATCTL), "--socket", sock, "metrics", "--openmetrics"], text=True)

            bundle_mb = du_bytes(APP) / (1024 * 1024)
            print("=== STATNEXT BENCHMARK RESULTS ===")
            print(f"PID:             {pid}")
            print(f"Bundle size:     {bundle_mb:.2f} MB")
            print(f"Footprint:       {parse_footprint(fp_out)}")
            print(f"PS (%CPU/RSS/T):\n{ps_out}")
            leaks_summary = (leaks_out.stdout + leaks_out.stderr).strip().splitlines()[:6]
            print("Leaks check:     " + (" | ".join(leaks_summary) if leaks_summary else "0 leaks"))
            print(f"API /v1/snapshot modules present: {[k for k in ('cpu','gpu','ram','disk','net','battery','sensors','clock','bluetooth') if snap.get(k) is not None]}")
            print(f"API /metrics lines:               {len(metrics_text.splitlines())}")
            print(f"API OpenMetrics EOF:              {om_text.endswith('# EOF' + chr(10))}")
            otlp_count = len(otlp['resourceMetrics'][0]['scopeMetrics'][0]['metrics'])
            print(f"API /v1/otlp/metrics count:       {otlp_count}")
            print(f"API /openapi.json version:        {openapi.get('openapi')}")
            print(f"statctl UDS snapshot ok:          {bool(json.loads(ctl_snap))}")
            print(f"statctl UDS openmetrics EOF:      {ctl_metrics.endswith('# EOF' + chr(10))}")
            print("\n=== FOOTPRINT BREAKDOWN (TOP 15) ===")
            print("\n".join(fp_out.splitlines()[:25]))
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


if __name__ == "__main__":
    main()
