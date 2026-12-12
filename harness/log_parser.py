"""仿真事件日志解析：将仿真输出转换为结构化中文表格与波形轨道。"""

from __future__ import annotations

import re

_KV_RE = re.compile(r"([a-zA-Z0-9_]+)=([^\s]+)")

LAMP_STATE_LABELS = {
    "sticky": "粘住至清除",
    "pulse": "只闪当拍",
}

STATE_LABELS = {
    "0": "空闲待命",
    "1": "双路查表",
    "2": "装入写回行",
    "3": "发写回请求",
    "4": "等写回确认",
    "5": "发回填请求",
    "6": "等回填数据",
    "7": "回填落定",
    "8": "按址清行",
    "9": "全片扫描",
    "10": "扫描步进",
    "11": "异常收口",
}

OP_LABELS = {
    "0": "读取",
    "1": "写入",
    "2": "按址失效",
    "3": "全片冲刷",
    "READ": "读取",
    "WRITE": "写入",
}


def parse_tagged_lines(log: str, prefix: str) -> list[dict[str, str]]:
    items: list[dict[str, str]] = []
    token = prefix + " "
    for raw in (log or "").splitlines():
        line = raw.strip()
        if not line.startswith(token):
            continue
        pairs = dict(_KV_RE.findall(line[len(token):]))
        if pairs:
            items.append(pairs)
    return items


def parse_summary(log: str) -> dict[str, str]:
    rows = parse_tagged_lines(log, "SUMMARY")
    return rows[-1] if rows else {}


def parse_wave_tracks(log: str, limit: int = 48) -> tuple[list[dict], list[list[str]]]:
    samples = parse_tagged_lines(log, "WAVE")[:limit]
    if not samples:
        return [], []

    cycles = [int(s.get("cyc", "0")) for s in samples]
    track_specs = [
        ("处理器请求", "req", "#7C1D35"),
        ("控制器应答", "rsp", "#1E6B52"),
        ("双路命中", "hit", "#255C7A"),
        ("慢存总线忙", "mem_v", "#9A5B13"),
        ("脏行写回", "mem_w", "#B83227"),
        ("选中路号", "way", "#4A453F"),
    ]
    # 守望采样日志另带粘灯、闪灯、报错拍三条灯态轨
    if any("lamp_s" in s for s in samples):
        track_specs.extend(
            [
                ("粘灯输出", "lamp_s", "#B0322A"),
                ("闪灯输出", "lamp_p", "#2C7A55"),
                ("报错应答拍", "err_beat", "#8B6D00"),
            ]
        )
    tracks = []
    for label, key, color in track_specs:
        tracks.append(
            {
                "label": label,
                "color": color,
                "values": [1 if s.get(key, "0") == "1" else 0 for s in samples],
                "cycles": cycles,
            }
        )

    event_rows: list[list[str]] = []
    prev_state = None
    has_lamp = any("lamp_s" in s for s in samples)
    for s in samples:
        st = s.get("state_s", s.get("state", "0"))
        interesting = (
            st != prev_state
            or s.get("req") == "1"
            or s.get("rsp") == "1"
            or s.get("mem_v") == "1"
            or s.get("err_beat") == "1"
            or s.get("timeout") == "1"
        )
        if interesting:
            base = [
                f"第 {s.get('cyc', '0')} 拍",
                STATE_LABELS.get(st, f"状态 {st}"),
                "发起" if s.get("req") == "1" else "空闲",
                "返回" if s.get("rsp") == "1" else "无",
                "命中" if s.get("hit") == "1" else "未中",
                "写回" if s.get("mem_w") == "1" else ("回填" if s.get("mem_v") == "1" else "无"),
                f"路 {s.get('way', '0')}",
            ]
            if has_lamp:
                base.extend(
                    [
                        "点亮" if s.get("lamp_s") == "1" else "熄灭",
                        "点亮" if s.get("lamp_p") == "1" else "熄灭",
                        "报错" if s.get("err_beat") == "1" else ("超时" if s.get("timeout") == "1" else "无"),
                    ]
                )
            event_rows.append(base)
            prev_state = st

    return tracks, event_rows[:30]


def parse_watchdog_wave(log: str, limit: int = 96) -> tuple[list[dict], list[list[str]]]:
    """守望日志专用波形：双规则灯轨与报错拍、超时拍逐拍采样。"""
    samples = parse_tagged_lines(log, "WAVE")[:limit]
    if not samples:
        return [], []
    cycles = [int(s.get("cyc", "0")) for s in samples]
    track_specs = [
        ("粘住规则灯", "lamp_s", "#B0322A"),
        ("只闪规则灯", "lamp_p", "#2C7A55"),
        ("报错应答拍", "err_beat", "#8B6D00"),
        ("超时判定拍", "timeout", "#5C4C8A"),
        ("黄金痕迹(粘)", "trace_s", "#8C5A2B"),
        ("黄金痕迹(闪)", "trace_p", "#3E6E8E"),
    ]
    tracks = [
        {
            "label": label,
            "color": color,
            "values": [1 if s.get(key, "0") == "1" else 0 for s in samples],
            "cycles": cycles,
        }
        for label, key, color in track_specs
    ]
    rows: list[list[str]] = []
    prev = None
    for s in samples:
        interesting = (
            s.get("err_beat") == "1"
            or s.get("timeout") == "1"
            or s.get("lamp_s") != prev
        )
        if interesting:
            rows.append(
                [
                    f"第 {s.get('cyc', '0')} 拍",
                    STATE_LABELS.get(s.get("state_s", "0"), "未知"),
                    "报错" if s.get("err_beat") == "1" else ("超时" if s.get("timeout") == "1" else "无"),
                    "点亮" if s.get("lamp_s") == "1" else "熄灭",
                    "点亮" if s.get("lamp_p") == "1" else "熄灭",
                    "痕迹尚存" if s.get("trace_s") == "1" else "无痕迹",
                    "痕迹尚存" if s.get("trace_p") == "1" else "无痕迹",
                    s.get("cnt_s", "0"),
                ]
            )
        prev = s.get("lamp_s")
    return tracks, rows[:40]
