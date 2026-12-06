#include <net/if.h>
#include <stdint.h>
#include <stddef.h>

typedef struct {
    char name[IF_NAMESIZE];
    uint64_t received;
    uint64_t sent;
    unsigned int index;
    unsigned char up;
} WMInterfaceCounter;

// Returns -1 when the kernel counters are unavailable.
int WMReadInterfaces(WMInterfaceCounter *counters, size_t capacity);

// Looks up a configured gateway in the existing ARP or IPv6 neighbor cache.
int WMReadGatewayHardwareAddress(const char *interface_name, const char *address, uint8_t output[6]);
