#!/bin/sh
set -e
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/data/runs"
mkdir -p "$OUT"
cd "$ROOT"
RTL="rtl/addr_decoder.v rtl/tag_array.v rtl/data_array.v rtl/repl_lru.v rtl/hit_arbiter.v rtl/wb_buffer.v rtl/refill_fsm.v rtl/maint_engine.v rtl/perf_counters.v rtl/bus_watchdog.v rtl/line_checksum.v rtl/waycache_top.v"

# 把告警灯规则调换到对面（只闪当拍）重新编译，验证两组样本的粘住结论互换
iverilog -g2005 -DWC_LAMP_PULSE_DEFAULT="1'b1" -I rtl -o "$OUT/watchdog_swap.vvp" $RTL tb/tb_watchdog_err.v
vvp "$OUT/watchdog_swap.vvp" 2>&1 | tee "$OUT/watchdog_swap.log"
grep -q "SIM_PASS watchdog_err" "$OUT/watchdog_swap.log"

python3 "$ROOT/scripts/emit_lamp_policy.py" "$OUT/watchdog_swap.log" "$OUT/lamp_policy_swap.json"

# 交叉核对：默认（粘住）与调换（只闪）两次运行的规则结论必须正好相反，且保持一致
python3 - "$OUT/lamp_policy.json" "$OUT/lamp_policy_swap.json" <<'PY'
import json, sys
base = json.load(open(sys.argv[1], encoding="utf-8"))
swap = json.load(open(sys.argv[2], encoding="utf-8"))
if base.get("rule") != "sticky" or swap.get("rule") != "pulse":
    print("LAMP_SWAP_FAIL rule_mismatch base=%s swap=%s" % (base.get("rule"), swap.get("rule")))
    raise SystemExit(1)
for key in ("sticky:burst_err", "sticky:single_err_idle"):
    if base["sample_verdict"].get(key) != "hold":
        print("LAMP_SWAP_FAIL base_%s=%s" % (key, base["sample_verdict"].get(key)))
        raise SystemExit(1)
for key in ("pulse:burst_err", "pulse:single_err_idle"):
    if swap["sample_verdict"].get(key) != "flash":
        print("LAMP_SWAP_FAIL swap_%s=%s" % (key, swap["sample_verdict"].get(key)))
        raise SystemExit(1)
# 实测灯态也必须互换：默认粘住时样本持续点亮，调换只闪后同一样本当拍过后熄灭
for sample in ("burst_err", "single_err_idle", "cold_reverify"):
    if base["lamp_active_samples"].get(sample) is not True:
        print("LAMP_SWAP_FAIL base_lamp_%s=%s" % (sample, base["lamp_active_samples"].get(sample)))
        raise SystemExit(1)
    if swap["lamp_active_samples"].get(sample) is not False:
        print("LAMP_SWAP_FAIL swap_lamp_%s=%s" % (sample, swap["lamp_active_samples"].get(sample)))
        raise SystemExit(1)
if swap.get("err_rsp_count") != base.get("err_rsp_count"):
    print("LAMP_SWAP_FAIL count %s vs %s" % (base.get("err_rsp_count"), swap.get("err_rsp_count")))
    raise SystemExit(1)
if not base.get("golden_trace_intact") or not swap.get("golden_trace_intact"):
    print("LAMP_SWAP_FAIL golden_trace")
    raise SystemExit(1)
print("LAMP_SWAP_PASS sticky_hold vs pulse_flash")
PY
