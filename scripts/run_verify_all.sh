#!/bin/sh
set -e
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
sh "$ROOT/scripts/run_batch_traces.sh"
sh "$ROOT/scripts/run_synth.sh"
sh "$ROOT/scripts/check_profiles.sh"
sh "$ROOT/scripts/run_lamp_rule_swap.sh"
echo "VERIFY_ALL_PASS"
