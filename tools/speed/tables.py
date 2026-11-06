#!/usr/bin/env python3
"""Where the time goes (stormcos#804): medians per machine type from stormcentral's
/api/v1/metrics, as the markdown tables in docs/SPEED.md.

    curl -s -H "Authorization: Bearer $(cat "$STORMCENTRAL_TOKEN_FILE")" \
        http://stormcentral.g8.lo/api/v1/metrics > metrics.json
    tools/speed/tables.py metrics.json [--check]

--check runs the built-in cases and needs no file.
"""
import json
import statistics as st
import sys

GROUPS = [
    ("pve cilium 12.58.x", lambda s: s["tag"] == "pvetest1" and s["version"].startswith("12.58")),
    ("pve cilium 12.61", lambda s: s["tag"] == "pvetest1" and s["version"].startswith("12.61")),
    ("pve flowsdn 12.58", lambda s: s["tag"] == "pvetest2" and s["version"].startswith("12.58")),
    ("pve flowsdn 12.61", lambda s: s["tag"] == "pvetest2" and s["version"].startswith("12.61")),
    ("Dell R230 12.58", lambda s: s["tag"] == "C2NR0Q2" and s["version"].startswith(("12.58", "12.61"))),
    ("Dell R6415 12.58-12.61", lambda s: s["tag"] == "forge1" and s["version"].startswith(("12.58", "12.61"))),
    ("X9 12.58-12.61", lambda s: s["tag"] in ("server1", "server7") and s["version"].startswith(("12.58", "12.61"))),
]
# Phases a run could separate; a console that loses a marker merges two, so
# each table also says what no phase accounts for.
PHASES = ("firmware", "stormbootx", "stormbootx_bootloader_kernel", "bootloader", "bootloader_kernel",
          "kernel", "bootloader_kernel_initramfs", "initramfs", "stormpump", "apiserver",
          "stormpump_apiserver", "kubelet", "kubelet_node", "node")
STEPS = ("scheduled", "wait", "image", "volumes", "sandbox", "init", "containers", "report")


def median(samples, key):
    v = [s["metrics"][key] for s in samples if key in s["metrics"]]
    return (st.median(v), len(v)) if v else (None, 0)


def phase_row(samples, prefix, total_key):
    total, n = median(samples, total_key)
    if total is None:
        return None
    parts, known = [], 0
    for p in PHASES:
        v, _ = median(samples, f"{prefix}_phase_{p}_ms")
        if v and v >= 50 and v < 600_000:  # past 600 s is a marker from the next boot (stormcentral#1183)
            parts.append(f"{p} {v / 1000:.1f} s ({100 * v / total:.0f} %)")
            known += v
    rest = total - known
    if abs(rest) >= 500:
        parts.append(f"{'not in a phase' if rest > 0 else 'phases overlap by'} {abs(rest) / 1000:.1f} s")
    return total, n, "; ".join(parts)


def step_row(samples, prefix):
    total, n = median(samples, f"{prefix}_ms")
    if total is None:
        return None
    kube, _ = median(samples, f"{prefix}_kubelet_total_ms")
    parts = []
    for p in STEPS:
        v, _ = median(samples, f"{prefix}_kubelet_{p}_ms")
        if v and v >= 5 and kube:
            parts.append(f"{p} {v:.0f} ({100 * v / kube:.0f} %)")
    return total, n, ", ".join(parts)


def report(samples):
    out = []
    for title, prefix, key in (("Boot: power to node Ready", "boot", "boot_to_node_ready_ms"),
                               ("Reboot: power to node Ready", "reboot", "reboot_to_node_ready_ms")):
        out += [f"### {title}", "", "| machine | median s | n | phases (median, share of the total) |", "|---|---:|---:|---|"]
        for name, match in GROUPS:
            row = phase_row([s for s in samples if match(s)], prefix, key)
            if row:
                out.append(f"| {name} | {row[0] / 1000:.1f} | {row[1]} | {row[2]} |")
        out.append("")
    out += ["### Install: power to reported laid, and the flow-over", "",
            "| machine | installed s | n | flow-over MB/s (median) | validation MB/s (median) | validation s (median) |",
            "|---|---:|---:|---:|---:|---:|"]
    for name, match in GROUPS:
        g = [s for s in samples if match(s)]
        total, n = median(g, "boot_to_installed_ms")
        if total is None:
            continue
        flow = [s["flow"] for s in g if s.get("flow")]
        rate = [f["mb_per_s"] for f in flow if f.get("mb_per_s")]
        val = [f["validation"] for f in flow if (f.get("validation") or {}).get("seconds")]
        out.append(f"| {name} | {total / 1000:.0f} | {n} | {st.median(rate) if rate else 0:.0f} | "
                   f"{st.median([v['mb_per_s'] for v in val]) if val else 0:.0f} | "
                   f"{st.median([v['seconds'] for v in val]) if val else 0:.0f} |")
    out.append("")
    for title, prefix in (("Container start, cold", "container_start"), ("Container start, warm", "warm_container_start"),
                          ("Claim, cold", "claim_bind_and_mount"), ("Claim, warm", "warm_claim_bind_and_mount")):
        out += [f"### {title}", "", "| machine | median ms | n | kubelet's steps, median ms (share of the kubelet's total) |", "|---|---:|---:|---|"]
        for name, match in GROUPS:
            row = step_row([s for s in samples if match(s)], prefix)
            if row:
                out.append(f"| {name} | {row[0]:.0f} | {row[1]} | {row[2]} |")
        out.append("")
    out += ["### VM start", "",
            "| machine | Running cold ms | Running warm ms | guest has an address, cold s | guest has an address, warm s |",
            "|---|---:|---:|---:|---:|"]
    for name, match in GROUPS:
        g = [s for s in samples if match(s)]
        vals = [median(g, k)[0] for k in ("vm_start_ms", "warm_vm_start_ms", "vm_guest_up_ms", "warm_vm_guest_up_ms")]
        if any(v is not None for v in vals):
            f = lambda v, d: "-" if v is None else f"{v / d:.0f}" if d == 1 else f"{v / d:.1f}"
            out.append(f"| {name} | {f(vals[0], 1)} | {f(vals[1], 1)} | {f(vals[2], 1000)} | {f(vals[3], 1000)} |")
    return "\n".join(out)


def check():
    sample = {"tag": "pvetest1", "version": "12.61", "metrics": {
        "boot_to_node_ready_ms": 20000, "boot_phase_firmware_ms": 5000, "boot_phase_initramfs_ms": 15000,
        "reboot_to_node_ready_ms": 10000, "reboot_phase_firmware_ms": 650000,
        "warm_container_start_ms": 200, "warm_container_start_kubelet_total_ms": 100,
        "warm_container_start_kubelet_sandbox_ms": 50, "warm_vm_guest_up_ms": 10000}}
    text = report([sample])
    assert "firmware 5.0 s (25 %)" in text, text
    assert "initramfs 15.0 s (75 %)" in text, text
    assert "firmware 650" not in text, "a marker from the next boot is not a phase"
    assert "not in a phase 10.0 s" in text, text
    assert "sandbox 50 (50 %)" in text, text
    assert report([]).count("| pve") == 0
    print("tables.py: PASS")


if __name__ == "__main__":
    if "--check" in sys.argv:
        check()
    else:
        print(report(json.load(open(sys.argv[1]))["samples"]))
