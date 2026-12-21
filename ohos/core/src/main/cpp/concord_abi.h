#pragma once

#include <cstddef>
#include <cstdint>

extern "C" {
struct ConcordOhosHost {
    void* context;
    bool (*protect)(void* context, int fd);
    void (*release)(void* context);
};

int concord_start();
int concord_set_platform_host(const ConcordOhosHost* host);
uint64_t concord_open_callback(bool (*deliver)(void*, const uint8_t*, size_t), void* context,
                               void (*release)(void*));
int concord_send(uint64_t session, const uint8_t* data, size_t length);
void concord_close(uint64_t session);
uint64_t concord_adopt_fd(int fd);
}
