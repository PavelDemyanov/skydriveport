#pragma once
#include <sys/types.h>
#include <stdint.h>
typedef struct {
    pid_t pid;
    uint64_t birth;
} SPIdentity;
SPIdentity sp_current(void);
int sp_matches(SPIdentity task);
int sp_finish(SPIdentity task);
int sp_watch(int input, int output, int limit, int pid, uint64_t birth);
double sp_clock(void);
