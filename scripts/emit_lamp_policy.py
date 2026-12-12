"""从总线守望仿真日志提炼告警灯规则口径，落盘为共享策略工件。

总线守望页、慢存回填页、时序采样页与联检终评均读取同一份工件，
确保“告警灯可见状态与灯色摘要 + 报错应答计数 + 粘灯规则 + 黄金主存痕迹”
四处口径严格一致，不出现各页各自解读。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

KV_RE = re.compile(r"([a-zA-Z0-9_]+)=([^\s]+)")
LIT = "amber"
DARK = "green"


def tagged(lines: list[str], prefix: str) -> list[dict[str, str]]:
    out: list[dict[str, str]] = []
    token = prefix + " "
    for raw in lines:
        line = raw.strip()
        if not line.startswith(token):
            continue
        pairs = dict(KV_RE.findall(line[len(token):]))
        if pairs:
            out.append(pairs)
    return out


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: emit_lamp_policy.py <watchdog.log> <out.json>", file=sys.stderr)
        return 2
    log_path = Path(sys.argv[1])
    out_path = Path(sys.argv[2])
    lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()

    active = tagged(lines, "LAMP_RULE_ACTIVE")
    summaries = tagged(lines, "SUMMARY")
    cases = tagged(lines, "LAMP_CASE")
    samples = tagged(lines, "STICKY_SAMPLE")
    rules = tagged(lines, "LAMP_RULE")

    active_rule = active[-1].get("mode", "unknown") if active else "unknown"
    if active_rule == "sticky_hold_until_clear":
        rule_key = "sticky"
        rule_cn = "粘住至清除"
    elif active_rule == "pulse_single_beat":
        rule_key = "pulse"
        rule_cn = "只闪当拍"
    else:
        rule_key = "unknown"
        rule_cn = "未判定"

    summary = summaries[-1] if summaries else {}
    try:
        err_rsp_count = int(summary.get("err_rsp_total", summary.get("err_rsp_count", "0")))
    except ValueError:
        err_rsp_count = 0

    # 灯色摘要：任一异常样本点亮用琥珀，全暗用绿；未报错对照常暗
    lit_samples = {
        c.get("case", ""): c.get("lamp_active") == "1"
        for c in cases
        if c.get("case")
    }
    dark_samples = {
        c.get("case", ""): c.get("lamp_active") == "0"
        for c in cases
        if c.get("case")
    }
    lamp_lit_color = LIT
    lamp_dark_color = DARK

    trace_ok = all(
        (c.get("trace_active") == "1") == (c.get("lamp_active") == "1")
        for c in cases
    )

    sample_verdict = {}
    for s in samples:
        key = (s.get("mode", ""), s.get("sample", ""))
        sample_verdict[f"{key[0]}:{key[1]}"] = s.get("verdict", "")

    payload = {
        "rule": rule_key,
        "rule_cn": rule_cn,
        "rule_label": next(
            (r.get("rule", "") for r in rules if r.get("mode") == rule_key), ""
        ),
        "lamp_lit_color": lamp_lit_color,
        "lamp_dark_color": lamp_dark_color,
        "err_rsp_count": err_rsp_count,
        "lamp_active_samples": lit_samples,
        "lamp_dark_samples": dark_samples,
        "golden_trace_intact": bool(trace_ok),
        "sample_verdict": sample_verdict,
        "pass": "SIM_PASS watchdog_err" in "\n".join(lines),
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"LAMP_POLICY rule={rule_key} cn={rule_cn} err_rsp_count={err_rsp_count} trace_ok={trace_ok}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
