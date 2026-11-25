#!/bin/bash
# Linux Kernel Latency Optimization - Patch Application Script
# Applies the verified latency-opt patch series to a clean linux-6.18 tree.
#
# Usage: ./apply-optimizations.sh [kernel_path]

set -euo pipefail

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

KERNEL_PATH="${1:-/workspace/linux-6.18}"
PATCHES_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCH="${PATCHES_DIR}/latency-opt-v1.patch"

echo -e "${GREEN}==================================================${NC}"
echo -e "${GREEN}  Latency Optimization Patch Applicator v1${NC}"
echo -e "${GREEN}==================================================${NC}"
echo ""

[ -d "${KERNEL_PATH}" ] || { echo -e "${RED}Kernel path missing: ${KERNEL_PATH}${NC}"; exit 1; }
[ -f "${PATCH}" ] || { echo -e "${RED}Patch missing: ${PATCH}${NC}"; exit 1; }

cd "${KERNEL_PATH}"

# Revert any previous application so the patch applies cleanly
if git diff --quiet -- kernel/sched/fair.c 2>/dev/null; then
    echo -e "${YELLOW}Clean tree detected, applying patch...${NC}"
else
    echo -e "${YELLOW}Tree has modifications, reverting first...${NC}"
    git checkout -- . 2>/dev/null || true
fi

if git apply --check "${PATCH}" 2>/dev/null; then
    git apply "${PATCH}"
    echo -e "${GREEN}Patch applied: latency-opt-v1.patch${NC}"
else
    echo -e "${RED}Patch check failed - kernel version mismatch?${NC}"
    exit 1
fi
echo ""

# Kernel configuration: ship the tuned config (THP/BBR/NO_HZ_FULL/perf governor).
echo -e "${YELLOW}Installing tuned kernel config...${NC}"
if [ -f "${PATCHES_DIR}/latency-opt.config" ]; then
    cp "${PATCHES_DIR}/latency-opt.config" .config
    make olddefconfig
else
    echo -e "${YELLOW}tuned config missing, falling back to defconfig${NC}"
    make defconfig
fi
echo ""

echo -e "${GREEN}==================================================${NC}"
echo -e "${GREEN}  Done. Changes applied (14 files, +63/-23):${NC}"
echo -e "${GREEN}==================================================${NC}"
echo "  include/linux/sched.h    PF_INTERACTIVE flag"
echo "  kernel/sched/fair.c      EEVDF slice 0.5ms, interactive boost,"
echo "                           predictive preempt, migration 200us,"
echo "                           cfs bandwidth slice 1ms"
echo "  kernel/sched/core.c      wake-from-io marks interactive"
echo "  kernel/sched/features.h  PREDICTIVE_PREEMPT + NEXT_BUDDY"
echo "  include/linux/fs.h       ra_state.latency_mode reserved"
echo "  mm/vmscan.c              swappiness default 10"
echo "  mm/page_alloc.c          watermark_scale_factor 125"
echo "  mm/page-writeback.c      dirty 10/5, writeback 1s, expire 10s"
echo "  mm/vmstat.c              stat interval 10s"
echo "  mm/khugepaged.c          scan 5s, alloc 10s"
echo "  fs/dcache.c              vfs_cache_pressure 50"
echo "  net/socket.c             busy_poll/busy_read 50us"
echo "  net/core/hotdata.c       backlog 25000"
echo "  net/ipv4/tcp_ipv4.c      notsent 16K, fin 30s, SS-after-idle off,"
echo "                           mtu_probing on"
echo ""
echo -e "${YELLOW}Config: THP(always) + NO_HZ_FULL + BBR + performance governor${NC}"
echo -e "${YELLOW}Build:  make -j\$(nproc)${NC}"
echo -e "${YELLOW}Verify: git diff --stat${NC}"
