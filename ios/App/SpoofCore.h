#ifndef SPOOFCORE_H
#define SPOOFCORE_H
#include <stdint.h>
int  sm_start(const char *pairing_path, const char *host, uint16_t port);
void sm_set_port(uint16_t port);
void sm_set(double latitude, double longitude);
void sm_clear(void);
char *sm_status(void);
void sm_free(char *p);
#endif
