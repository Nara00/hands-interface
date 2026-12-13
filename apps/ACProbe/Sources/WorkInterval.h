// C shim around os_workgroup intervals: the C functions are refined for Swift, and calling them from C
// keeps the probe independent of the Swift overlay's naming.
#ifndef ACPROBE_WORK_INTERVAL_H
#define ACPROBE_WORK_INTERVAL_H
#include <stdint.h>

/// Creates a work interval (public AudioWorkInterval API) and joins the calling thread to it.
/// `join_result` receives 0 on success, an errno otherwise. Always returns a handle; pass it to acp_wi_leave.
void *acp_wi_create_and_join(int *join_result);
/// Marks the start of one unit of deadline-bound work. Times are mach_absolute_time ticks.
int acp_wi_start(void *handle, uint64_t start, uint64_t deadline);
int acp_wi_finish(void *handle);
void acp_wi_leave(void *handle);
#endif
