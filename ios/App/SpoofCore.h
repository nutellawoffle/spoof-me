#include <stdint.h>

int sm_start(const char *pairing_path, const char *host, uint16_t port);
void sm_set_port(uint16_t port);
void sm_set_ddi_dir(const char *path);
void sm_connect(void);
void sm_set(double latitude, double longitude);
void sm_clear(void);
int sm_state(void);
char *sm_status(void);
void sm_free(char *p);
void sm_wg_start(void);
int sm_host_start(const char *pairing_path, const char *name);
void sm_host_stop(void);
int sm_host_phase(void);
char *sm_host_text(void);
char *sm_host_pin(void);
char *sm_host_identifier(void);
char *sm_host_txt(void);
