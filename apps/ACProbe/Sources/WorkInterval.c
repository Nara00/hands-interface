#include "WorkInterval.h"

#include <AudioToolbox/AudioToolbox.h>
#include <os/workgroup.h>
#include <stdlib.h>

typedef struct {
    os_workgroup_interval_t wg;
    os_workgroup_join_token_s token;
    int joined;
} acp_wi;

void *acp_wi_create_and_join(int *join_result) {
    acp_wi *h = calloc(1, sizeof(acp_wi));
    h->wg = AudioWorkIntervalCreate("aircontrol.infer", OS_CLOCK_MACH_ABSOLUTE_TIME, NULL);
    int r = h->wg ? os_workgroup_join(h->wg, &h->token) : -1;
    h->joined = (r == 0);
    if (join_result) *join_result = r;
    return h;
}

int acp_wi_start(void *handle, uint64_t start, uint64_t deadline) {
    acp_wi *h = handle;
    return h->joined ? os_workgroup_interval_start(h->wg, start, deadline, NULL) : -1;
}

int acp_wi_finish(void *handle) {
    acp_wi *h = handle;
    return h->joined ? os_workgroup_interval_finish(h->wg, NULL) : -1;
}

void acp_wi_leave(void *handle) {
    acp_wi *h = handle;
    if (h->joined) os_workgroup_leave(h->wg, &h->token);
    free(h);
}
