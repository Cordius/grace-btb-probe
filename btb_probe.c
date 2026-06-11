/*
 * btb_probe.c — Grace BTB Region-Based Behavior Microbenchmark
 *
 * 目的:
 *   验证 NVIDIA Grace (Neoverse V2) 的 BTB 是否按 2MB 虚拟地址区域组织，
 *   是否存在 SemiAnalysis 所描述的 24-region 降速和 32-region 断崖行为。
 *
 * 方法:
 *   1. mmap 多个 2MB 对齐的可执行区域
 *   2. 每个区域写入带内循环的密集分支机器码
 *   3. C wrapper 高频轮转调用所有活跃区域 (真正的 region 交叉)
 *   4. 外部 perf stat 采集 branch-misses、cycles、instructions
 *
 * 编译 (Grace/ARM64 上):
 *   gcc -O2 -o btb_probe btb_probe.c
 *
 * 运行:
 *   ./btb_probe                    # 默认测试 1..40 regions
 *   ./btb_probe 20 45              # 指定范围
 *   ./run_probe.sh                 # 自动化 perf stat 采集
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <sys/mman.h>
#include <errno.h>

/* =====================================================================
 *  常量与配置
 * ===================================================================== */

#define MAX_REGIONS         45           /* 最大测试区域数 */
#define REGION_SIZE         (2UL << 20)  /* 2 MB — BTB region 粒度 */
#define BRANCHES_PER_REGION 500          /* 每个区域内的分支数 */
#define INNER_ITERS         500          /* 每次函数调用的内循环次数 */
#define OUTER_ITERS         50000        /* 外层轮转次数 */

/* 基地址: 用户空间中段，避开 heap/stack/mmap
 * 可通过 BTB_BASE_ADDR 环境变量覆盖 */
#define DEFAULT_BASE_ADDR   0x0000006000000000UL

typedef void (*func_t)(uint64_t inner_iters);

/* =====================================================================
 *  ARM64 指令编码 (AArch64 ISA)
 * ===================================================================== */

static inline uint32_t enc_cbz_x0(int32_t offset_bytes) {
    /* CBZ X0, <pc + offset>
     * 编码: 0110100 | sz=1 | imm19 | Rn=0 */
    return (0x34u << 24) | (((offset_bytes >> 2) & 0x7FFFF) << 5);
}

static inline uint32_t enc_cbnz_x0(int32_t offset_bytes) {
    /* CBNZ X0, <pc + offset>
     * 编码: 0110101 | sz=1 | imm19 | Rn=0 */
    return (0x35u << 24) | (((offset_bytes >> 2) & 0x7FFFF) << 5);
}

static inline uint32_t enc_sub_x0_imm(uint32_t imm) {
    /* SUB X0, X0, #imm
     * 编码: sf=1 | 1000101 | sh=0 | imm12 | Rn=0 | Rd=0 */
    return 0xD1000000u | ((imm & 0xFFF) << 10);
}

static inline uint32_t enc_ret(void) {
    /* RET (X30) */
    return 0xD65F03C0u;
}

static inline uint32_t enc_nop(void) {
    return 0xD503201Fu;
}

/* =====================================================================
 *  代码生成
 *
 *  每个 2MB region 内的代码结构:
 *
 *    入口: X0 = inner_iters (内循环计数)
 *
 *    inner_loop:                        ; 内循环开始
 *      [500 个交替 CBZ/CBNZ 分支对，每个跳过一条 NOP]
 *      SUB  X0, X0, #1                 ; 递减内循环计数
 *      CBNZ X0, <inner_loop>           ; X0 非零 → 继续内循环
 *      RET                              ; X0 为零 → 返回调用者
 *
 *  分支行为:
 *    CBZ  X0, skip — X0 > 0 (循环中) → not taken → 跳过 NOP
 *    CBNZ X0, skip — X0 > 0 (循环中) → taken    → 跳过 NOP
 *    方向预测器轻松学习 → mispredict ≈ 0
 *    唯一的 mispredict 来源 = BTB 丢失分支条目
 *
 *  关键设计 — 内循环 + 快速返回:
 *    每次调用只跑 INNER_ITERS 次分支就返回。
 *    C wrapper 高频轮转所有 region → BTB 必须同时追踪所有活跃 region。
 *    如果 region 数超过 BTB 容量 → BTB 条目被逐出 → mispredict 飙升。
 * ===================================================================== */

static void generate_region_code(uint32_t *code, int nbranches) {
    int pos = 0;

    /* 记录内循环起始位置 */
    int loop_top = pos;

    /* 生成 500 个交替的 CBZ/CBNZ 分支 */
    for (int i = 0; i < nbranches; i++) {
        if (i % 2 == 0) {
            /* CBZ X0, +16 — 跳过下一条 NOP */
            code[pos++] = enc_cbz_x0(16);
            code[pos++] = enc_nop();
        } else {
            /* CBNZ X0, +16 — 跳过下一条 NOP */
            code[pos++] = enc_cbnz_x0(16);
            code[pos++] = enc_nop();
        }
    }

    /* SUB X0, X0, #1 — 递减内循环计数 */
    code[pos++] = enc_sub_x0_imm(1);

    /* CBNZ X0, <loop_top> — 回到内循环开始
     * 负偏移: (loop_top - pos) * 4 bytes */
    int32_t back_offset = (loop_top - pos) * 4;
    code[pos++] = enc_cbnz_x0(back_offset);

    /* RET — 内循环结束，返回 */
    code[pos++] = enc_ret();

    printf("    [codegen] %d branches, %d instructions (%d bytes)\n",
           nbranches, pos, pos * 4);
}

/* =====================================================================
 *  内存映射: 分配 2MB 对齐的可执行区域
 * ===================================================================== */

static void *alloc_region(void *target_addr) {
    int flags = MAP_PRIVATE | MAP_ANONYMOUS;
#ifdef MAP_FIXED_NOREPLACE
    flags |= MAP_FIXED_NOREPLACE;
#endif

    void *p = mmap(target_addr, REGION_SIZE,
                   PROT_READ | PROT_WRITE | PROT_EXEC,
                   flags, -1, 0);

    if (p == MAP_FAILED) {
        /* 回退: 过量分配 4MB，取其中 2MB 对齐子区域 */
        size_t overalloc = REGION_SIZE * 2;
        void *raw = mmap(NULL, overalloc,
                         PROT_READ | PROT_WRITE | PROT_EXEC,
                         MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (raw == MAP_FAILED) {
            perror("mmap fallback failed");
            return NULL;
        }
        uintptr_t aligned = ((uintptr_t)raw + REGION_SIZE - 1)
                            & ~(REGION_SIZE - 1);
        return (void *)aligned;
    }

    return p;
}

/* =====================================================================
 *  主调度循环: 高频轮转所有活跃 region
 *
 *  每轮: R0(inner) → R1(inner) → ... → RN(inner) → R0(inner) → ...
 *  共 OUTER_ITERS 轮。
 *
 *  每次 region 调用只执行 INNER_ITERS 次内循环就返回，
 *  然后立即切换到下一个 region。
 *  这迫使 BTB 同时追踪所有活跃 region 的分支信息。
 * ===================================================================== */

static void rapid_interleave(func_t *regions, int num_regions) {
    for (int outer = 0; outer < OUTER_ITERS; outer++) {
        for (int r = 0; r < num_regions; r++) {
            regions[r](INNER_ITERS);
        }
    }
}

/* =====================================================================
 *  主程序
 * ===================================================================== */

int main(int argc, char *argv[]) {
    int min_regions = 1;
    int max_regions = 40;

    if (argc >= 2) max_regions = atoi(argv[1]);
    if (argc >= 3) min_regions = atoi(argv[2]);
    if (min_regions < 1) min_regions = 1;
    if (max_regions > MAX_REGIONS) max_regions = MAX_REGIONS;
    if (min_regions > max_regions) min_regions = max_regions;

    /* 获取基地址 */
    uintptr_t base = DEFAULT_BASE_ADDR;
    const char *env_addr = getenv("BTB_BASE_ADDR");
    if (env_addr) base = strtoul(env_addr, NULL, 0);

    printf("╔══════════════════════════════════════════════════════════╗\n");
    printf("║     Grace BTB Region Behavior Microbenchmark            ║\n");
    printf("╠══════════════════════════════════════════════════════════╣\n");
    printf("║  Region size:        2 MB (aligned)                     ║\n");
    printf("║  Branches/region:    %-5d                              ║\n",
           BRANCHES_PER_REGION);
    printf("║  Inner loop iters:   %-5d  (per call)                  ║\n",
           INNER_ITERS);
    printf("║  Outer loop iters:   %-5d  (interleave rounds)         ║\n",
           OUTER_ITERS);
    printf("║  Region range:       %d .. %d\n", min_regions, max_regions);
    printf("║  Base address:       0x%lx\n", (unsigned long)base);
    printf("╚══════════════════════════════════════════════════════════╝\n\n");

    /* ── 分配 ── */
    void   *raw_regions[MAX_REGIONS];
    func_t  funcs[MAX_REGIONS];

    printf("[1/3] 分配 %d 个 2MB 可执行区域...\n", max_regions);
    for (int i = 0; i < max_regions; i++) {
        void *addr = (void *)(base + (uintptr_t)i * REGION_SIZE);
        raw_regions[i] = alloc_region(addr);
        if (!raw_regions[i]) {
            fprintf(stderr, "错误: 无法分配 region %d @ %p (%s)\n",
                    i, addr, strerror(errno));
            return 1;
        }
        funcs[i] = (func_t)raw_regions[i];
        printf("  Region %2d: %p  (region-id: 0x%lx)\n",
               i, raw_regions[i],
               (unsigned long)((uintptr_t)raw_regions[i] >> 21));
    }

    /* ── 生成机器码 ── */
    printf("\n[2/3] 生成分支密集代码...\n");
    for (int i = 0; i < max_regions; i++) {
        printf("  Region %d:", i);
        generate_region_code((uint32_t *)raw_regions[i],
                             BRANCHES_PER_REGION);
        __builtin___clear_cache(
            (char *)raw_regions[i],
            (char *)raw_regions[i] + REGION_SIZE);
    }

    /* ── 验证 ── */
    printf("\n[验证] 单 region 试跑 (10 iters)... ");
    fflush(stdout);
    funcs[0](10);
    printf("OK\n");

    /* ── 预热 ── */
    printf("[预热] %d outer iters × %d regions... ",
           2000, max_regions);
    fflush(stdout);
    for (int w = 0; w < 2000; w++) {
        for (int r = 0; r < max_regions; r++) {
            funcs[r](INNER_ITERS);
        }
    }
    printf("OK\n");

    /* ── 测量 ── */
    printf("\n[3/3] 扫描 region 数量 %d..%d (每轮 %d outer iters)...\n",
           min_regions, max_regions, OUTER_ITERS);
    printf("%-10s  %-12s\n", "Regions", "Status");
    printf("──────────────────────────\n");

    for (int n = min_regions; n <= max_regions; n++) {
        rapid_interleave(funcs, n);

        const char *marker = "";
        if (n == 24) marker = " ← 假设降速点";
        if (n == 32) marker = " ← 假设 flush 点";
        if (n == 33) marker = " ← flush 后";

        printf("  %2d        done%s\n", n, marker);
        fflush(stdout);
    }

    printf("\n╔══════════════════════════════════════════════════════════╗\n");
    printf("║  完成。用 run_probe.sh 配合 perf stat 采集硬件事件。     ║\n");
    printf("╚══════════════════════════════════════════════════════════╝\n");

    return 0;
}
