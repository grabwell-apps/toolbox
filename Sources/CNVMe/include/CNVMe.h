#ifndef GW_CNVME_H
#define GW_CNVME_H
#include <stdint.h>

/// Reads an NVMe drive's health log (512 bytes) and, when `identify` is not NULL, its controller identify data
/// (4096 bytes) through the NVMe SMART interface macOS publishes in IOKit for user programs. `bsdName` is a whole
/// disk such as "disk0". Returns 0 on success, 1 when the drive has no NVMe SMART interface, 2 when reading failed.
int gw_nvme_read(const char *bsdName, uint8_t *log512, uint8_t *identify4096);

/// Reads one NVMe log page (`page`, `dwords` zero-based count of 32-bit words) into `out`.
int gw_nvme_log_page(const char *bsdName, uint32_t page, uint32_t dwords, uint8_t *out);

#endif
