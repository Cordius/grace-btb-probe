#!/usr/bin/env python3
"""
plot_results.py — 可视化 Grace BTB 探测结果

用法:
    python3 plot_results.py                # 默认读取 results.csv
    python3 plot_results.py results.csv    # 指定文件

输出:
    btb_probe_results.png
"""

import sys
import csv
import os

try:
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    HAS_MPL = True
except ImportError:
    HAS_MPL = False


def load_csv(path):
    """读取 results.csv"""
    data = {
        'regions': [],
        'branch_miss_rate': [],
        'branch_mpki': [],
        'ipc': [],
        'frontend_stall': [],
        'itlb_misses': [],
    }

    with open(path) as f:
        reader = csv.DictReader(f)
        for row in reader:
            n = int(row['regions'])
            data['regions'].append(n)

            def safe_float(key):
                v = row.get(key, 'N/A')
                return float(v) if v != 'N/A' and v else None

            data['branch_miss_rate'].append(safe_float('branch_miss_rate_pct'))
            data['branch_mpki'].append(safe_float('branch_mpki'))
            data['ipc'].append(safe_float('ipc'))
            data['frontend_stall'].append(safe_float('frontend_stall_pct'))
            data['itlb_misses'].append(safe_float('itlb_misses'))

    return data


def plot_ascii(data):
    """无 matplotlib 时的 ASCII 图表"""
    print("\n" + "=" * 60)
    print("  Branch Misprediction Rate vs Active 2MB Regions")
    print("=" * 60)

    rates = [(n, r) for n, r in zip(data['regions'], data['branch_miss_rate']) if r is not None]
    if not rates:
        print("  (无数据)")
        return

    max_rate = max(r for _, r in rates)
    if max_rate == 0:
        max_rate = 1.0

    width = 50
    for n, rate in rates:
        bar_len = int(rate / max_rate * width)
        marker = ""
        if n == 24:
            marker = " ← 24"
        elif n == 32:
            marker = " ← 32"
        elif n == 33:
            marker = " ← 33"
        print(f"  {n:2d} |{'█' * bar_len}{'░' * (width - bar_len)}| {rate:.2f}%{marker}")

    print("=" * 60)

    # IPC 图
    ipcs = [(n, ipc) for n, ipc in zip(data['regions'], data['ipc']) if ipc is not None]
    if ipcs:
        print("\n  IPC vs Active 2MB Regions")
        print("=" * 60)
        max_ipc = max(ipc for _, ipc in ipcs)
        for n, ipc in ipcs:
            bar_len = int(ipc / max_ipc * width)
            marker = ""
            if n == 24:
                marker = " ← 24"
            elif n == 32:
                marker = " ← 32"
            print(f"  {n:2d} |{'█' * bar_len}{'░' * (width - bar_len)}| {ipc:.3f}{marker}")
        print("=" * 60)


def plot_matplotlib(data, output_path):
    """生成高质量图表"""
    fig, axes = plt.subplots(2, 2, figsize=(14, 10))
    fig.suptitle('Grace BTB Region Behavior Probe', fontsize=16, fontweight='bold')

    regions = data['regions']

    # 标记假设的临界点
    for ax in axes.flat:
        ax.axvline(x=24, color='orange', linestyle='--', alpha=0.7, label='24 regions (hypothesized degradation)')
        ax.axvline(x=32, color='red', linestyle='--', alpha=0.7, label='32 regions (hypothesized flush)')

    # 1. Branch Misprediction Rate
    ax = axes[0, 0]
    rates = data['branch_miss_rate']
    ax.plot(regions, rates, 'b-o', markersize=4, linewidth=1.5)
    ax.set_xlabel('Active 2MB Regions')
    ax.set_ylabel('Branch Miss Rate (%)')
    ax.set_title('Branch Misprediction Rate')
    ax.grid(True, alpha=0.3)
    ax.legend(fontsize=8)

    # 2. Branch MPKI
    ax = axes[0, 1]
    mpki = data['branch_mpki']
    ax.plot(regions, mpki, 'r-o', markersize=4, linewidth=1.5)
    ax.set_xlabel('Active 2MB Regions')
    ax.set_ylabel('Branch MPKI')
    ax.set_title('Branch Mispredictions per 1000 Instructions')
    ax.grid(True, alpha=0.3)
    ax.legend(fontsize=8)

    # 3. IPC
    ax = axes[1, 0]
    ipc = data['ipc']
    ax.plot(regions, ipc, 'g-o', markersize=4, linewidth=1.5)
    ax.set_xlabel('Active 2MB Regions')
    ax.set_ylabel('IPC')
    ax.set_title('Instructions Per Cycle')
    ax.grid(True, alpha=0.3)
    ax.legend(fontsize=8)

    # 4. Frontend Stall
    ax = axes[1, 1]
    fe = data['frontend_stall']
    ax.plot(regions, fe, 'm-o', markersize=4, linewidth=1.5)
    ax.set_xlabel('Active 2MB Regions')
    ax.set_ylabel('Frontend Stall (%)')
    ax.set_title('Frontend Stalled Cycles')
    ax.grid(True, alpha=0.3)
    ax.legend(fontsize=8)

    plt.tight_layout()
    plt.savefig(output_path, dpi=150, bbox_inches='tight')
    print(f"图表已保存: {output_path}")


def main():
    csv_path = sys.argv[1] if len(sys.argv) > 1 else 'results.csv'

    if not os.path.exists(csv_path):
        print(f"错误: {csv_path} 不存在。先运行 run_probe.sh")
        sys.exit(1)

    data = load_csv(csv_path)
    print(f"已加载 {len(data['regions'])} 个测试点")

    # 打印摘要表
    print(f"\n{'Regions':>8} {'BR-Miss%':>10} {'MPKI':>8} {'IPC':>8} {'FE-Stall%':>10}")
    print("-" * 50)
    for i, n in enumerate(data['regions']):
        br = data['branch_miss_rate'][i]
        mpki = data['branch_mpki'][i]
        ipc = data['ipc'][i]
        fe = data['frontend_stall'][i]
        print(f"{n:>8} {br or 'N/A':>10} {mpki or 'N/A':>8} "
              f"{ipc or 'N/A':>8} {fe or 'N/A':>10}")

    # ASCII 图表 (总是输出)
    plot_ascii(data)

    # matplotlib 图表 (如果有)
    if HAS_MPL:
        plot_matplotlib(data, 'btb_probe_results.png')
    else:
        print("\n(安装 matplotlib 可生成高质量 PNG: pip install matplotlib)")


if __name__ == '__main__':
    main()
