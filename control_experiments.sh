#!/bin/bash
#
# control_experiments.sh — 排除 iTLB/iCache 混淆因素的对照实验
#
# BTB 问题不是唯一可能导致 branch-misses 上升的因素:
#   - iTLB miss: 代码跨越过多 4K 页 → 指令 TLB 抖动
#   - iCache miss: 代码总量超过 L1I (64KB) → 取指延迟
#
# 本脚本通过以下对照实验隔离 BTB 效应:
#
#   实验 A: 用 2MB hugepage 承载代码 → 消除 iTLB 混淆
#   实验 B: 仅活跃 2 个 region 但总代码量相同 → 验证 region 数 (而非代码量) 是关键
#   实验 C: 改变分支密度 → 验证是 region 数而非分支总数驱动
#
set -euo pipefail

echo "╔══════════════════════════════════════════════════════════╗"
echo "║  对照实验: 排除 iTLB/iCache 混淆因素                     ║"
echo "╚══════════════════════════════════════════════════════════╝"

if [ ! -f ./btb_probe ]; then
    echo "错误: 先编译 btb_probe"
    exit 1
fi

EVENTS="cycles,instructions,branch-misses,stalled-cycles-frontend,L1-icache-load-misses,iTLB-load-misses"

# ═══════════════════════════════════════════════════════════
#  实验 A: 2MB Hugepage 对照
#
#  如果 iTLB 是混淆因素:
#    - 普通 4K 页: 每个 2MB region = 512 个 iTLB entry
#    - 2MB hugepage: 每个 2MB region = 1 个 iTLB entry
#    如果 hugepage 下 branch-miss 行为不变 → iTLB 不是原因 → BTB 嫌疑加大
#
#  前提: 系统需有可用 hugepage
#    echo 64 > /sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
# ═══════════════════════════════════════════════════════════

echo ""
echo "═══ 实验 A: 2MB Hugepage 对照 ═══"
echo ""

HP_AVAILABLE=$(cat /sys/kernel/mm/hugepages/hugepages-2048kB/free_hugepages 2>/dev/null || echo 0)
if [ "$HP_AVAILABLE" -lt 40 ]; then
    echo "⚠️  可用 2MB hugepage 不足 (当前: $HP_AVAILABLE, 需要: 40+)"
    echo "   请运行: sudo sh -c 'echo 64 > /sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages'"
    echo "   跳过实验 A"
else
    echo "可用 hugepage: $HP_AVAILABLE"
    echo "使用 BTB_HUGEPAGE=1 运行 (需要 btb_probe 支持 hugepage flag)"
    echo ""
    echo "  普通页 (baseline):"
    perf stat -e "$EVENTS" -- ./btb_probe 35 35 2>&1 | tee /tmp/control_A_normal.txt

    echo ""
    echo "  Hugepage:"
    BTB_HUGEPAGE=1 perf stat -e "$EVENTS" -- ./btb_probe 35 35 2>&1 | tee /tmp/control_A_hugepage.txt

    echo ""
    echo "  比较 iTLB-load-misses:"
    grep -i itlb /tmp/control_A_normal.txt || true
    grep -i itlb /tmp/control_A_hugepage.txt || true
fi

# ═══════════════════════════════════════════════════════════
#  实验 B: Region 数量 vs 代码总量
#
#  如果代码总量 (而非 region 数) 是驱动因素:
#    - 2 个 region × 2000 branches = 4000 总分支
#    - 20 个 region × 200 branches  = 4000 总分支
#    两者代码量相同，但 region 数不同
#    如果 branch-miss 行为相同 → 代码量驱动 (iCache 嫌疑)
#    如果 branch-miss 差异大 → region 数驱动 (BTB 嫌疑)
# ═══════════════════════════════════════════════════════════

echo ""
echo "═══ 实验 B: Region 数量 vs 代码总量 ═══"
echo ""
echo "  此实验需要修改 BRANCHES_PER_REGION 编译参数:"
echo ""
echo "  配置 1: 2 regions × 2000 branches"
echo "    gcc -O2 -DBRANCHES=2000 -o btb_probe_2k btb_probe.c -lm"
echo "    perf stat -e $EVENTS -- ./btb_probe_2k 2 2"
echo ""
echo "  配置 2: 20 regions × 200 branches"
echo "    gcc -O2 -DBRANCHES=200 -o btb_probe_200 btb_probe.c -lm"
echo "    perf stat -e $EVENTS -- ./btb_probe_200 20 20"
echo ""
echo "  如果配置 2 的 branch-miss 远高于配置 1 → BTB region 效应"
echo "  如果两者接近 → 代码总量效应 (iCache/BTB entry 容量)"

# ═══════════════════════════════════════════════════════════
#  实验 C: 同 region 数，不同交叉模式
#
#  如果 BTB 是 region-based 的:
#    - 顺序执行 (region 0 全部跑完 → region 1 → ...): BTB 只需跟踪 1 个 region
#    - 交叉执行 (round-robin): BTB 需同时跟踪所有 region
#    如果顺序执行的 branch-miss 远低于交叉执行 → BTB 同时追踪假说成立
# ═══════════════════════════════════════════════════════════

echo ""
echo "═══ 实验 C: 执行模式对比 ═══"
echo ""
echo "  交叉模式 (默认, 迫使 BTB 同时追踪所有 region):"
echo "    perf stat -e $EVENTS -- ./btb_probe 35 35"
echo ""
echo "  顺序模式 (需修改代码: 每个 region 连续跑完再切下一个):"
echo "    修改 interleave_run() 为 sequential_run()"
echo "    perf stat -e $EVENTS -- ./btb_probe_seq 35 35"
echo ""
echo "  如果顺序模式 branch-miss ≈ 0 而交叉模式 branch-miss 飙升"
echo "  → BTB 容量瓶颈确认 (region 同时追踪需求超过容量)"

echo ""
echo "╔══════════════════════════════════════════════════════════╗"
echo "║  对照实验方案输出完毕                                     ║"
echo "║  根据实验 A/B/C 的结果综合判断:                           ║"
echo "║                                                          ║"
echo "║  BTB region 效应确认条件:                                 ║"
echo "║    ✅ 实验 A: hugepage 不改变 branch-miss 拐点            ║"
echo "║    ✅ 实验 B: 多 region 比少 region 的 branch-miss 更高    ║"
echo "║    ✅ 实验 C: 交叉模式比顺序模式的 branch-miss 更高        ║"
echo "║                                                          ║"
echo "║  三个条件全满足 → BTB region-based 行为确认               ║"
echo "╚══════════════════════════════════════════════════════════╝"
