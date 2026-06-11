#!/bin/bash
#
# run_probe.sh — 自动化 Grace BTB 探测与 perf 数据采集
#
# 用法:
#   ./run_probe.sh              # 完整测试 (1..40 regions)
#   ./run_probe.sh 20 40        # 指定范围
#   ./run_probe.sh 22 35        # 精细扫描拐点附近
#
# 输出:
#   results.csv — 可直接用 gnuplot/Python 绘图
#   results.txt — 完整 perf stat 输出
#
set -euo pipefail

MIN_REGIONS=${1:-1}
MAX_REGIONS=${2:-40}

# ── 前置检查 ──
if ! command -v perf &>/dev/null; then
    echo "错误: perf 未安装。"
    exit 1
fi

if [ ! -f ./btb_probe ]; then
    echo "编译 btb_probe..."
    gcc -O2 -o btb_probe btb_probe.c || { echo "编译失败"; exit 1; }
fi

if ! perf stat -e cycles -- sleep 0.1 &>/dev/null; then
    echo "错误: perf 无法访问硬件计数器。"
    echo "尝试: sudo sysctl -w kernel.perf_event_paranoid=-1"
    exit 1
fi

# ── 输出文件 ──
CSV="results.csv"
TXT="results.txt"
echo "regions,cycles,instructions,branch_misses,branch_instrs,stalled_fe,stalled_be,l1i_misses,itlb_misses,ipc,miss_rate_pct,mpki,fe_stall_pct" > "$CSV"
> "$TXT"

echo ""
echo "╔══════════════════════════════════════════════════════════╗"
echo "║  Grace BTB Probe — Perf Collection                      ║"
echo "╠══════════════════════════════════════════════════════════╣"
echo "║  Regions: $MIN_REGIONS .. $MAX_REGIONS"
echo "╚══════════════════════════════════════════════════════════╝"
echo ""

# ── 采集函数: 附加 perf 到 probe 进程 ──
collect_one() {
    local n=$1
    local perf_out
    perf_out=$(mktemp /tmp/btb_perf.XXXXXX)

    # 启动 probe (单个 region 数，跑完自动退出)
    ./btb_probe "$n" "$n" >/dev/null 2>&1 &
    local pid=$!

    # 等 probe 启动 + 短暂预热
    sleep 0.3

    # perf stat 附加采样 (直到 probe 结束)
    perf stat -p "$pid" \
        -e cycles,instructions,branch-misses,branch-instructions,\
stalled-cycles-frontend,stalled-cycles-backend,\
L1-icache-load-misses,iTLB-load-misses \
        -o "$perf_out" \
        --timeout 30 2>/dev/null || true

    wait "$pid" 2>/dev/null || true

    # ── 解析 ──
    local get_val() {
        grep -i "$1" "$perf_out" 2>/dev/null | head -1 | \
            awk '{gsub(/,/,"",$1); print $1}' | grep -oE '^[0-9]+$' | head -1
    }

    local cyc ins brm bri sfe sbe l1i itlb
    cyc=$(get_val "cycles")
    ins=$(get_val "instructions")
    brm=$(get_val "branch-misses")
    bri=$(get_val "branch-instructions")
    sfe=$(get_val "stalled-cycles-frontend")
    sbe=$(get_val "stalled-cycles-backend")
    l1i=$(get_val "icache-load-misses")
    itlb=$(get_val "iTLB-load-misses")

    # 计算派生指标
    local ipc="N/A" miss="N/A" mpki="N/A" fep="N/A"
    [ -n "$cyc" ] && [ -n "$ins" ] && [ "$cyc" -gt 0 ] 2>/dev/null && \
        ipc=$(awk "BEGIN{printf \"%.3f\",$ins/$cyc}")
    [ -n "$brm" ] && [ -n "$bri" ] && [ "$bri" -gt 0 ] 2>/dev/null && \
        miss=$(awk "BEGIN{printf \"%.2f\",($brm/$bri)*100}")
    [ -n "$brm" ] && [ -n "$ins" ] && [ "$ins" -gt 0 ] 2>/dev/null && \
        mpki=$(awk "BEGIN{printf \"%.2f\",($brm/$ins)*1000}")
    [ -n "$sfe" ] && [ -n "$cyc" ] && [ "$cyc" -gt 0 ] 2>/dev/null && \
        fep=$(awk "BEGIN{printf \"%.1f\",($sfe/$cyc)*100}")

    local marker=""
    [ "$n" -eq 24 ] && marker=" ⚠️"
    [ "$n" -eq 32 ] && marker=" ⛔"
    [ "$n" -eq 33 ] && marker=" 🔴"

    printf "  %2d  IPC=%-6s  miss=%-6s%%  MPKI=%-6s  FE=%-5s%%  iTLB=%-8s%s\n" \
        "$n" "$ipc" "$miss" "$mpki" "$fep" "${itlb:-?}" "$marker"

    echo "$n,$cyc,$ins,$brm,$bri,$sfe,$sbe,$l1i,$itlb,$ipc,$miss,$mpki,$fep" >> "$CSV"

    { echo "=== Region $n ==="; cat "$perf_out" 2>/dev/null; echo; } >> "$TXT"
    rm -f "$perf_out"
}

# ── 主循环 ──
for n in $(seq "$MIN_REGIONS" "$MAX_REGIONS"); do
    collect_one "$n"
done

echo ""
echo "╔══════════════════════════════════════════════════════════╗"
echo "║  完成                                                    ║"
echo "║  CSV:  results.csv                                       ║"
echo "║  详情: results.txt                                       ║"
echo "║  绘图: python3 plot_results.py                           ║"
echo "╚══════════════════════════════════════════════════════════╝"
