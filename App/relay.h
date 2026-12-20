#ifndef BRIDGE_RELAY_H
#define BRIDGE_RELAY_H
#include <stdint.h>
/* start/stop called on one control thread. Start returns errno, or 0. */
int bridge_start(uint16_t port);
void bridge_stop(void);
int bridge_running(void);
unsigned bridge_clients(void);
uint64_t bridge_tcp_bytes(void);
uint64_t bridge_udp_sent(void);
uint64_t bridge_udp_received(void);
#endif
