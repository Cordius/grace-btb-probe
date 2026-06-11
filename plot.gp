# Grace BTB Region Behavior Probe — gnuplot 脚本
# 用法: gnuplot -p plot.gp

set terminal pngcairo enhanced size 1400,1000 font 'Arial,12'
set output 'btb_probe_results.png'

set multiplot layout 2,2 title "Grace BTB Region Behavior Probe" font "Arial,16"

# 假设临界点标记
set arrow from 24,graph 0 to 24,graph 1 nohead lc rgb "orange" lw 2 dt 2 front
set arrow from 32,graph 0 to 32,graph 1 nohead lc rgb "red" lw 2 dt 2 front

# 1. Branch Misprediction Rate
set xlabel "Active 2MB Regions"
set ylabel "Branch Miss Rate (%)"
set title "Branch Misprediction Rate"
set grid
set label "24" at 24,graph 0.95 center textcolor rgb "orange"
set label "32" at 32,graph 0.95 center textcolor rgb "red"
plot 'results.csv' using 1:12 with linespoints pt 7 ps 0.8 lc rgb "blue" \
     title "branch miss %"

# 2. Branch MPKI
unset label
set ylabel "Branch MPKI"
set title "Branch Misses per 1K Instructions"
plot 'results.csv' using 1:13 with linespoints pt 7 ps 0.8 lc rgb "red" \
     title "MPKI"

# 3. IPC
set ylabel "IPC"
set title "Instructions Per Cycle"
plot 'results.csv' using 1:11 with linespoints pt 7 ps 0.8 lc rgb "green" \
     title "IPC"

# 4. Frontend Stall
set ylabel "Frontend Stall (%)"
set title "Frontend Stalled Cycles"
plot 'results.csv' using 1:14 with linespoints pt 7 ps 0.8 lc rgb "purple" \
     title "frontend stall %"

unset multiplot
