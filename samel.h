#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

void samel_overlay_start(void);
void samel_set_aim(bool on);
bool samel_aim_on(void);
bool samel_ready(void);
void samel_cycle_mode(void);
int  samel_mode(void);

#ifdef __cplusplus
}
#endif
