#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app_bin="${1:-dist/Clash Mini.app/Contents/MacOS/clash-min}"
if [[ ! -x "$app_bin" ]]; then
  app_bin="/Applications/Clash Mini.app/Contents/MacOS/clash-min"
fi
if [[ ! -x "$app_bin" ]]; then
  printf 'Clash Mini executable not found. Build the app first.\n' >&2
  exit 1
fi

python3 - "$app_bin" <<'PY'
import json, os, re, shutil, subprocess, sys, time, uuid

app_bin = sys.argv[1]

def sysctl(key):
    return subprocess.run(["sysctl", "-n", key], capture_output=True, text=True).stdout.strip()

os_ver = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip()
os_build = subprocess.run(["sw_vers", "-buildVersion"], capture_output=True, text=True).stdout.strip()
arch = os.uname().machine
model = sysctl("hw.model")
cpu = sysctl("machdep.cpu.brand_string") or arch
ram_gb = int(sysctl("hw.memsize") or "0") / (1024 ** 3)
mihomo_bin = os.path.join(os.path.dirname(os.path.dirname(app_bin)), "Resources", "mihomo")
mihomo_ver = subprocess.run([mihomo_bin, "-v"], capture_output=True, text=True).stdout.splitlines()[0] if os.path.exists(mihomo_bin) else "unknown"

print(f"Environment: macOS {os_ver} ({os_build}) · {model} · {cpu} · {ram_gb:.0f} GB RAM · {arch}")
print(f"Mihomo: {mihomo_ver}\n")

def parse_footprint(pid):
    out = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True).stdout
    m = re.search(r"Footprint:\s*([0-9.]+\s*[KMG]B)", out)
    return m.group(1) if m else "N/A"

def to_mb(val_str):
    m = re.match(r"([0-9.]+)\s*([KMG]B)", val_str)
    if not m:
        return 0.0
    num, unit = float(m.group(1)), m.group(2)
    if unit == "KB": return num / 1024.0
    if unit == "MB": return num
    if unit == "GB": return num * 1024.0
    return 0.0

def parse_cputime(pid):
    out = subprocess.run(["ps", "-p", str(pid), "-o", "time="], capture_output=True, text=True).stdout.strip()
    if not out:
        return 0.0
    parts = out.split(":")
    if len(parts) == 2:
        return int(parts[0]) * 60.0 + float(parts[1])
    if len(parts) == 3:
        return int(parts[0]) * 3600.0 + int(parts[1]) * 60.0 + float(parts[2])
    return 0.0

def measure_pids(main_pid, demo_dir, window_secs=4.0):
    pg = subprocess.run(["pgrep", "-f", demo_dir], capture_output=True, text=True)
    extra_pids = [int(x) for x in pg.stdout.split() if x.isdigit() and int(x) != main_pid]
    all_pids = [main_pid] + extra_pids

    t1 = {p: parse_cputime(p) for p in all_pids}
    time.sleep(window_secs)
    t2 = {p: parse_cputime(p) for p in all_pids}

    app_stats = {"fp": 0.0, "rss": 0.0, "cpu": 0.0}
    core_stats = {"fp": 0.0, "rss": 0.0, "cpu": 0.0}
    sup_stats = {"fp": 0.0, "rss": 0.0, "cpu": 0.0}

    for p in all_pids:
        ps_out = subprocess.run(["ps", "-p", str(p), "-o", "rss=,comm="], capture_output=True, text=True).stdout.strip()
        if not ps_out:
            continue
        parts = ps_out.split(None, 1)
        if len(parts) < 2:
            continue
        rss_mb = int(parts[0]) / 1024.0
        cpu_pct = max(0.0, (t2.get(p, 0.0) - t1.get(p, 0.0)) / window_secs * 100.0)
        comm = parts[1]
        fp_mb = to_mb(parse_footprint(p))
        if p == main_pid:
            bucket = app_stats
        elif "mihomo" in os.path.basename(comm):
            bucket = core_stats
        else:
            bucket = sup_stats
        bucket["fp"] += fp_mb
        bucket["rss"] += rss_mb
        bucket["cpu"] += cpu_pct

    return app_stats, core_stats, sup_stats

def run_scenario(name, mini_mode=False, silent=False):
    demo_dir = f"/tmp/clash-mini-bench-{uuid.uuid4().hex[:8]}"
    os.makedirs(demo_dir, exist_ok=True)
    pid_uuid = str(uuid.uuid4()).upper()
    demo_yaml = """mixed-port: 0
mode: rule
proxies:
  - name: Node-A
    type: direct
  - name: Node-B
    type: direct
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - Node-A
      - Node-B
      - DIRECT
rules:
  - DOMAIN-SUFFIX,example.com,Proxy
  - MATCH,DIRECT
"""
    with open(os.path.join(demo_dir, "profiles.json"), "w") as f:
        json.dump({
            "profiles": [{"id": pid_uuid, "name": "Demo Profile", "yaml": demo_yaml, "updated": 787000000, "overrideIDs": []}],
            "active": pid_uuid, "overrides": [], "dns": False, "sniff": False, "mode": "rule", "selectedNodes": {}
        }, f)

    env = os.environ.copy()
    env["CLASH_MIN_DATA"] = demo_dir
    args = [app_bin, "-miniWindowMode", "YES" if mini_mode else "NO", "-clashMinInterfaceLanguage", "zh-Hans"]
    if silent:
        args += ["-clashMinSilentLaunch", "YES"]
    proc = subprocess.Popen(
        args,
        env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    try:
        time.sleep(5.0)
        app_s, core_s, sup_s = measure_pids(proc.pid, demo_dir)
        total_fp = app_s["fp"] + core_s["fp"] + sup_s["fp"]
        total_rss = app_s["rss"] + core_s["rss"] + sup_s["rss"]
        total_cpu = app_s["cpu"] + core_s["cpu"] + sup_s["cpu"]
        print(f"| {name} | {app_s['fp']:.1f} MB ({app_s['rss']:.1f} MB RSS) | {core_s['fp']:.1f} MB ({core_s['rss']:.1f} MB RSS) | {sup_s['fp']:.1f} MB | {total_fp:.1f} MB ({total_rss:.1f} MB RSS) | {total_cpu:.1f}% |")
    finally:
        proc.terminate()
        try: proc.wait(timeout=5)
        except subprocess.TimeoutExpired: proc.kill()
        shutil.rmtree(demo_dir, ignore_errors=True)

print("| 场景 | Clash Mini 主进程 | Mihomo 内核 | 守护进程 | 合计物理内存 (RSS) | 合计 CPU |")
print("| --- | --- | --- | --- | --- | --- |")
run_scenario("主窗口（标准模式）", mini_mode=False)
run_scenario("Mini 模式窗口", mini_mode=True)
run_scenario("后台静默（无窗口）", silent=True)
PY
