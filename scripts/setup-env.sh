#!/bin/bash
# Latency-opt kernel build environment setup
# The sandbox resets packages between sessions; this restores everything needed
# to build the patched kernel, then builds and smoke-tests it in QEMU.
#
# Usage: ./setup-env.sh [/path/to/linux-6.18]

set -e
KERNEL="${1:-/workspace/linux-6.18}"
DIR="$(cd "$(dirname "$0")" && pwd)"

echo "[1/5] Installing build dependencies (gcc, make, flex, bison, bc, libelf, openssl, qemu)"
apt-get update -qq
apt-get install -y -qq \
    build-essential flex bison bc libelf-dev libssl-dev \
    qemu-system-x86 cpio gzip xz-utils

echo "[2/5] Applying latency-opt patch + tuned config"
"${DIR}/apply-optimizations.sh" "${KERNEL}"

echo "[3/5] Building kernel (3 jobs)"
cd "${KERNEL}"
make -j3

echo "[4/5] Recording checksum"
sha256sum arch/x86/boot/bzImage | tee "${DIR}/bzImage.sha256"
gzip -9 -c arch/x86/boot/bzImage > "${DIR}/bzImage.gz"

echo "[5/5] QEMU smoke boot (expect kernel banner, then no-root panic)"
timeout 40 qemu-system-x86_64 \
    -kernel arch/x86/boot/bzImage \
    -append "console=ttyS0 panic=1" \
    -nographic -m 512 -no-reboot \
    > "${DIR}/boot-serial.log" 2>&1 || true

echo "--- boot log tail ---"
tail -20 "${DIR}/boot-serial.log"
echo
echo "Done. Artifacts in ${DIR}: bzImage.gz, bzImage.sha256, boot-serial.log"
