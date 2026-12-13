#ifndef SPOOFCORE_H
#define SPOOFCORE_H
int  sm_start(const char *pairing_path, const char *host);
void sm_set(double latitude, double longitude);
void sm_clear(void);
char *sm_status(void);
void sm_free(char *p);
#endif
