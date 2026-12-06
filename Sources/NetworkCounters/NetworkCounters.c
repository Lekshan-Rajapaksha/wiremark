#include "NetworkCounters.h"
#include <arpa/inet.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <netinet/in.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/sysctl.h>

struct route_header {
    uint16_t length;
    uint8_t version;
    uint8_t type;
};

static const unsigned char *socket_address_end(const unsigned char *address, const unsigned char *end) {
    if (end - address < 2) return NULL;
    size_t padded = address[0] == 0 ? sizeof(uint32_t) :
        (address[0] + sizeof(uint32_t) - 1) & ~(sizeof(uint32_t) - 1);
    return padded <= (size_t)(end - address) ? address + padded : NULL;
}

static int read_interface_name(const struct if_msghdr2 *message, const struct route_header *header,
                               char name[IF_NAMESIZE]) {
    if ((message->ifm_addrs & RTA_IFP) == 0) return 0;
    const unsigned char *address = (const unsigned char *)header + sizeof(*message);
    const unsigned char *end = (const unsigned char *)header + message->ifm_msglen;
    for (unsigned int bit = 1; bit < RTA_IFP; bit <<= 1) {
        if ((message->ifm_addrs & bit) == 0) continue;
        address = socket_address_end(address, end);
        if (address == NULL) return 0;
    }

    const size_t offset = offsetof(struct sockaddr_dl, sdl_data);
    if (end - address < offset || address[0] < offset || address[0] > end - address || address[1] != AF_LINK) return 0;
    size_t length = address[offsetof(struct sockaddr_dl, sdl_nlen)];
    if (length == 0 || length >= IF_NAMESIZE || length > address[0] - offset) return 0;
    memcpy(name, address + offset, length);
    name[length] = '\0';
    return 1;
}

int WMReadInterfaces(WMInterfaceCounter *counters, size_t capacity) {
    int mib[] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
    size_t length = 0;
    if (sysctl(mib, 6, NULL, &length, NULL, 0) != 0) return -1;
    if (length == 0) return 0;

    char *buffer = malloc(length);
    if (buffer == NULL) return -1;
    if (sysctl(mib, 6, buffer, &length, NULL, 0) != 0) {
        free(buffer);
        return -1;
    }

    size_t count = 0;
    for (size_t offset = 0; offset + sizeof(struct route_header) <= length;) {
        const struct route_header *header = (const void *)(buffer + offset);
        if (header->length < sizeof(*header) || header->length > length - offset) break;
        offset += header->length;
        if (header->version != RTM_VERSION || header->type != RTM_IFINFO2 ||
            header->length < sizeof(struct if_msghdr2)) continue;
        if (count == capacity) {
            free(buffer);
            return -1;
        }

        struct if_msghdr2 message;
        memcpy(&message, header, sizeof(message));
        WMInterfaceCounter counter = {0};
        if (!read_interface_name(&message, header, counter.name) &&
            if_indextoname(message.ifm_index, counter.name) == NULL) continue;
        counter.index = message.ifm_index;
        counter.received = message.ifm_data.ifi_ibytes;
        counter.sent = message.ifm_data.ifi_obytes;
        counter.up = (message.ifm_flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING);
        counters[count++] = counter;
    }

    free(buffer);
    return (int)count;
}

int WMReadGatewayHardwareAddress(const char *interface_name, const char *address, uint8_t output[6]) {
    unsigned int index = if_nametoindex(interface_name);
    if (index == 0) return 0;

    struct in_addr address4;
    struct in6_addr address6;
    int family;
    if (inet_pton(AF_INET, address, &address4) == 1) {
        family = AF_INET;
    } else if (inet_pton(AF_INET6, address, &address6) == 1) {
        family = AF_INET6;
    } else {
        return 0;
    }

    int mib[] = {CTL_NET, PF_ROUTE, 0, family, NET_RT_FLAGS, RTF_LLINFO};
    size_t length = 0;
    if (sysctl(mib, 6, NULL, &length, NULL, 0) != 0 || length == 0) return 0;
    unsigned char *buffer = malloc(length);
    if (buffer == NULL) return 0;
    if (sysctl(mib, 6, buffer, &length, NULL, 0) != 0) {
        free(buffer);
        return 0;
    }

    int found = 0;
    const unsigned char *limit = buffer + length;
    for (const unsigned char *entry = buffer; limit - entry >= sizeof(struct rt_msghdr);) {
        struct rt_msghdr message;
        memcpy(&message, entry, sizeof(message));
        if (message.rtm_msglen < sizeof(message) || message.rtm_msglen > limit - entry) break;
        const unsigned char *ip = entry + sizeof(message);
        entry += message.rtm_msglen;
        if (message.rtm_version != RTM_VERSION ||
            (message.rtm_addrs & (RTA_DST | RTA_GATEWAY)) != (RTA_DST | RTA_GATEWAY)) continue;
        const unsigned char *link = socket_address_end(ip, entry);
        if (link == NULL || ip[1] != family) continue;

        if (family == AF_INET) {
            size_t offset = offsetof(struct sockaddr_in, sin_addr);
            if (ip[0] < offset + sizeof(address4) || memcmp(ip + offset, &address4, sizeof(address4)) != 0) continue;
        } else {
            struct in6_addr candidate;
            size_t offset = offsetof(struct sockaddr_in6, sin6_addr);
            if (ip[0] < offset + sizeof(candidate)) continue;
            memcpy(&candidate, ip + offset, sizeof(candidate));
            if (IN6_IS_ADDR_LINKLOCAL(&candidate)) candidate.s6_addr[2] = candidate.s6_addr[3] = 0;
            if (memcmp(&candidate, &address6, sizeof(candidate)) != 0) continue;
        }
        if (entry - link < offsetof(struct sockaddr_dl, sdl_data) ||
            link[0] < offsetof(struct sockaddr_dl, sdl_data) || link[0] > entry - link || link[1] != AF_LINK) continue;
        struct sockaddr_dl header;
        memcpy(&header, link, offsetof(struct sockaddr_dl, sdl_data));
        size_t start = offsetof(struct sockaddr_dl, sdl_data) + header.sdl_nlen;
        if (header.sdl_index != index || header.sdl_alen != 6 || start + 6 > header.sdl_len) continue;
        if ((link[start] & 1) != 0 || memcmp(link + start, (uint8_t[6]){0}, 6) == 0) continue;
        memcpy(output, link + start, 6);
        found = 1;
        break;
    }
    free(buffer);
    return found;
}
