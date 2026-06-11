# Grace BTB Region Behavior Probe

## 目的

通过微基准测试，验证 NVIDIA Grace (Neoverse V2) 处理器的 BTB (Branch Target Buffer) 是否呈现 SemiAnalysis 描述的 region-based 行为：
- 32 个 2MB VA region slot
- >24 regions 性能降速
- >32 regions 全 flush 断崖

## 文件

```
grace-btb-probe/
├── btb_probe.c              # 主微基准: ARM64 机器码生成 + 多 region 调度
├── run_probe.sh             # 自动化 perf stat 采集 (1..N regions)
├── plot_results.py          # Python 可视化 (matplotlib + ASCII fallback)
├── plot.gp                  # gnuplot 替代方案
├── control_experiments.sh   # 排除 iTLB/iCache 混淆的对照实验
└── CLAUDE.md                # 本文件
```

## 快速开始

```bash
# 1. 编译
gcc -O2 -o btb_probe btb_probe.c -lm

# 2. 快速验证 (无 perf，先确保代码能跑)
./btb_probe 5 5

# 3. 自动化采集 (需要 perf 权限)
sudo sysctl -w kernel.perf_event_paranoid=0
chmod +x run_probe.sh
./run_probe.sh 1 40

# 4. 可视化
python3 plot_results.py
# 或: gnuplot -p plot.gp
```

## 预期结果

```
如果 SemiAnalysis 假设为真:

Branch Miss Rate (%)
│
│                          ╱ ← 32 regions: 断崖
│                        ╱
│                      ╱
│                    ╱   ← 24 regions: 开始降速
│                  ╱
│────────────────
│
└──────────────────────────────────
  1   10   20  24  30 32  40
         Active 2MB Regions
```

## 对照实验

详见 `control_experiments.sh`。三个维度隔离 BTB 效应：

| 实验 | 排除的混淆因素 | 方法 |
|------|---------------|------|
| A | iTLB miss | 用 2MB hugepage 承载代码 |
| B | iCache 容量 | 保持代码总量不变，改变 region 数 |
| C | 执行模式 | 顺序 vs 交叉执行对比 |

## 关键 PMU 事件

| 事件 | 含义 | 与 BTB 的关系 |
|------|------|---------------|
| `BR_MIS_PRED_RETIRED` | 已退休的误预测分支 | 直接指标 |
| `STALL_SLOT_FRONTEND` | 前端空转 slot (Grace errata 不可靠!) | 用 `STALL_SLOT` 替代 |
| `L1I_CACHE_REFILL` | L1I cache miss refill | 排除 iCache 混淆 |
| `ITLB_WALK_REFILL` | iTLB miss page walk | 排除 iTLB 混淆 |
