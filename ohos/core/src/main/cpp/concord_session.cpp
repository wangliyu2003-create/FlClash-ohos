#include "concord_abi.h"
#include "napi/native_api.h"

#include <chrono>
#include <condition_variable>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <string>
#include <unistd.h>

namespace {

constexpr size_t MAX_FRAME_SIZE = 16 * 1024 * 1024;
constexpr auto PROTECT_TIMEOUT = std::chrono::seconds(2);

struct ProtectRequest {
    explicit ProtectRequest(int fd) : fd(fd) {}
    ~ProtectRequest() { if (fd >= 0) close(fd); }

    int fd;
    const std::chrono::steady_clock::time_point deadline = std::chrono::steady_clock::now() + PROTECT_TIMEOUT;
    std::mutex mutex;
    std::condition_variable changed;
    bool finished = false;
    bool protectedSocket = false;

    void Complete(bool allowed) {
        const std::lock_guard<std::mutex> lock(mutex);
        if (finished) return;
        finished = true;
        protectedSocket = allowed;
        close(fd);
        fd = -1;
        changed.notify_one();
    }
};

struct ProtectCompletion {
    std::shared_ptr<ProtectRequest> request;
    bool allowed;
};

napi_value Boolean(napi_env env, bool value) {
    napi_value result = nullptr;
    napi_get_boolean(env, value, &result);
    return result;
}

napi_value Integer(napi_env env, int64_t value) {
    napi_value result = nullptr;
    napi_create_int64(env, value, &result);
    return result;
}

void InvokeReceiver(napi_env env, napi_value receiver, void*, void* data) {
    const std::unique_ptr<std::string> frame(static_cast<std::string*>(data));
    if (!env || !receiver) return;

    napi_value argument = nullptr;
    if (napi_create_string_utf8(env, frame->data(), frame->size(), &argument) != napi_ok) return;
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    napi_call_function(env, undefined, receiver, 1, &argument, nullptr);
}

bool DeliverFrame(void* context, const uint8_t* bytes, size_t size) {
    auto receiver = static_cast<napi_threadsafe_function>(context);
    if (size > MAX_FRAME_SIZE) return false;

    auto frame = std::make_unique<std::string>(reinterpret_cast<const char*>(bytes), size);
    if (napi_call_threadsafe_function(receiver, frame.get(), napi_tsfn_nonblocking) != napi_ok) return false;
    frame.release();
    return true;
}

void ReleaseReceiver(void* context) {
    napi_release_threadsafe_function(static_cast<napi_threadsafe_function>(context), napi_tsfn_release);
}

napi_value FinishProtect(napi_env env, napi_callback_info info) {
    void* data = nullptr;
    napi_get_cb_info(env, info, nullptr, nullptr, nullptr, &data);
    auto* completion = static_cast<ProtectCompletion*>(data);
    if (completion->request) {
        completion->request->Complete(completion->allowed);
        completion->request.reset();
    }
    return nullptr;
}

void DeleteProtectCompletion(napi_env, void* data, void*) {
    delete static_cast<ProtectCompletion*>(data);
}

napi_value ProtectCallback(napi_env env, const std::shared_ptr<ProtectRequest>& request, bool allowed) {
    auto completion = std::make_unique<ProtectCompletion>(ProtectCompletion{request, allowed});
    napi_value callback = nullptr;
    if (napi_create_function(env, nullptr, 0, FinishProtect, completion.get(), &callback) != napi_ok ||
        napi_add_finalizer(env, callback, completion.get(), DeleteProtectCompletion, nullptr, nullptr) != napi_ok) {
        return nullptr;
    }
    completion.release();
    return callback;
}

void InvokeProtect(napi_env env, napi_value callback, void*, void* data) {
    std::unique_ptr<std::shared_ptr<ProtectRequest>> pending(static_cast<std::shared_ptr<ProtectRequest>*>(data));
    auto& request = *pending;
    if (!env || !callback || std::chrono::steady_clock::now() >= request->deadline) {
        request->Complete(false);
        return;
    }
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    napi_value arg = Integer(env, request->fd);
    napi_value promise = nullptr;
    bool isPromise = false;
    if (napi_call_function(env, undefined, callback, 1, &arg, &promise) != napi_ok ||
        napi_is_promise(env, promise, &isPromise) != napi_ok || !isPromise) {
        napi_value exception = nullptr;
        napi_get_and_clear_last_exception(env, &exception);
        request->Complete(false);
        return;
    }
    napi_value then = nullptr;
    napi_value callbacks[] = {ProtectCallback(env, request, true), ProtectCallback(env, request, false)};
    if (!callbacks[0] || !callbacks[1] || napi_get_named_property(env, promise, "then", &then) != napi_ok ||
        napi_call_function(env, promise, then, 2, callbacks, nullptr) != napi_ok) {
        napi_value exception = nullptr;
        napi_get_and_clear_last_exception(env, &exception);
        request->Complete(false);
    }
}

bool ProtectSocket(void* context, int fd) {
    // Keep the original socket alive if the JS callback settles after our deadline.
    const int ownedFd = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (ownedFd < 0) return false;

    auto request = std::make_shared<ProtectRequest>(ownedFd);
    auto pending = std::make_unique<std::shared_ptr<ProtectRequest>>(request);
    if (napi_call_threadsafe_function(static_cast<napi_threadsafe_function>(context), pending.get(),
                                     napi_tsfn_nonblocking) != napi_ok) return false;
    pending.release();

    std::unique_lock<std::mutex> lock(request->mutex);
    return request->changed.wait_until(lock, request->deadline, [&] { return request->finished; }) &&
           request->protectedSocket;
}

napi_value SetPlatformHost(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value callback = nullptr;
    napi_valuetype type = napi_undefined;
    napi_get_cb_info(env, info, &argc, &callback, nullptr, nullptr);
    if (argc == 1) napi_typeof(env, callback, &type);
    if (concord_start() != 0) return Boolean(env, false);

    if (type == napi_undefined) return Boolean(env, concord_set_platform_host(nullptr) == 0);
    if (type == napi_null) {
        const ConcordOhosHost noTunnel = {nullptr, nullptr, nullptr};
        return Boolean(env, concord_set_platform_host(&noTunnel) == 0);
    }
    if (type != napi_function) return Boolean(env, false);

    napi_value name = nullptr;
    napi_create_string_utf8(env, "ConcordProtect", NAPI_AUTO_LENGTH, &name);
    napi_threadsafe_function protect = nullptr;
    if (napi_create_threadsafe_function(env, callback, nullptr, name, 128, 1, nullptr, nullptr,
                                       nullptr, InvokeProtect, &protect) != napi_ok) {
        return Boolean(env, false);
    }
    napi_unref_threadsafe_function(env, protect);
    const ConcordOhosHost host = {protect, ProtectSocket, ReleaseReceiver};
    return Boolean(env, concord_set_platform_host(&host) == 0);
}

napi_value OpenSession(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value receiver = nullptr;
    napi_valuetype type = napi_undefined;
    napi_get_cb_info(env, info, &argc, &receiver, nullptr, nullptr);
    if (argc != 1 || napi_typeof(env, receiver, &type) != napi_ok || type != napi_function) {
        napi_throw_type_error(env, nullptr, "A Concord frame callback is required");
        return nullptr;
    }
    if (concord_start() != 0) return Integer(env, 0);

    napi_value name = nullptr;
    napi_create_string_utf8(env, "ConcordSession", NAPI_AUTO_LENGTH, &name);
    napi_threadsafe_function callback = nullptr;
    if (napi_create_threadsafe_function(env, receiver, nullptr, name, 128, 1, nullptr, nullptr,
                                       nullptr, InvokeReceiver, &callback) != napi_ok) {
        return Integer(env, 0);
    }
    napi_unref_threadsafe_function(env, callback);
    return Integer(env, static_cast<int64_t>(concord_open_callback(DeliverFrame, callback, ReleaseReceiver)));
}

napi_value SendFrame(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int64_t session = 0;
    size_t length = 0;
    if (argc != 2 || napi_get_value_int64(env, args[0], &session) != napi_ok || session <= 0 ||
        napi_get_value_string_utf8(env, args[1], nullptr, 0, &length) != napi_ok || length > MAX_FRAME_SIZE) {
        return Boolean(env, false);
    }
    std::string frame(length + 1, '\0');
    if (napi_get_value_string_utf8(env, args[1], frame.data(), frame.size(), &length) != napi_ok) {
        return Boolean(env, false);
    }
    return Boolean(env, concord_send(static_cast<uint64_t>(session),
                                     reinterpret_cast<const uint8_t*>(frame.data()), length) != 0);
}

napi_value CloseSession(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value arg = nullptr;
    napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr);
    int64_t session = 0;
    if (argc == 1 && napi_get_value_int64(env, arg, &session) == napi_ok && session > 0) {
        concord_close(static_cast<uint64_t>(session));
    }
    return nullptr;
}

napi_value AdoptTunFd(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value arg = nullptr;
    napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr);
    int32_t fd = -1;
    if (argc != 1 || napi_get_value_int32(env, arg, &fd) != napi_ok || fd < 0) return Integer(env, 0);

    // VpnConnection owns the original descriptor. Concord consumes the duplicate on every path.
    return Integer(env, static_cast<int64_t>(concord_adopt_fd(dup(fd))));
}

}  // namespace

static napi_value Init(napi_env env, napi_value exports) {
    const napi_property_descriptor methods[] = {
        {"openConcordSession", nullptr, OpenSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendConcordFrame", nullptr, SendFrame, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"closeConcordSession", nullptr, CloseSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"adoptConcordTunFd", nullptr, AdoptTunFd, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setConcordPlatformHost", nullptr, SetPlatformHost, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods);
    return exports;
}

static napi_module module = {
    .nm_version = 1,
    .nm_register_func = Init,
    .nm_modname = "core",
};

extern "C" __attribute__((constructor)) void RegisterCoreModule() {
    napi_module_register(&module);
}
