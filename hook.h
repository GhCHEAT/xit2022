#pragma once
#include <stdbool.h>

#ifdef USE_DOBBY
#include "dobby.h"
static inline bool vn_hook(void *target, void *repl, void **orig) {
    if (!target) return false;
    return DobbyHook(target, (dobby_dummy_func_t)repl,
                     (dobby_dummy_func_t *)orig) == 0;
}
#else
#include <substrate.h>
static inline bool vn_hook(void *target, void *repl, void **orig) {
    if (!target) return false;
    return MSHookFunction(target, repl, orig) == 0;
}
#endif
