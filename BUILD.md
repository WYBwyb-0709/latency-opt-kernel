# Verified Build

Built from the patch and config in this repo, including the review fixes.

| Field | Value |
|---|---|
| Kernel version | 7.4.0-rc2 |
| bzImage sha256 | `a4b5f14d2ff7d110b18dd218ec0fe5881abd898073c71305defb32e962f80fdc` |
| bzImage size | 15148544 bytes |
| Host | x86_64, 3 vCPU, gcc 13.3 |

## Embedded config (extracted from bzImage)

```

```

## Reproduce

```bash
./scripts/apply-optimizations.sh /path/to/kernel
cd /path/to/kernel && make -j$(nproc)
```
