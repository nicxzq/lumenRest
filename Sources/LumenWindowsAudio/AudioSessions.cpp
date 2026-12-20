#include "LumenWindowsAudio.h"

#include <windows.h>
#include <audiopolicy.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

using Microsoft::WRL::ComPtr;

namespace {
bool hasActiveSession(IMMDevice *device) {
    ComPtr<IAudioSessionManager2> manager;
    ComPtr<IAudioSessionEnumerator> sessions;
    int count = 0;
    if (FAILED(device->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr,
                                reinterpret_cast<void **>(manager.GetAddressOf()))) ||
        FAILED(manager->GetSessionEnumerator(&sessions)) ||
        FAILED(sessions->GetCount(&count))) {
        return false;
    }
    for (int index = 0; index < count; ++index) {
        ComPtr<IAudioSessionControl> session;
        AudioSessionState state = AudioSessionStateInactive;
        if (SUCCEEDED(sessions->GetSession(index, &session)) &&
            SUCCEEDED(session->GetState(&state)) && state == AudioSessionStateActive) {
            return true;
        }
    }
    return false;
}

bool scanCaptureEndpoints() {
    ComPtr<IMMDeviceEnumerator> enumerator;
    ComPtr<IMMDeviceCollection> endpoints;
    UINT count = 0;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(enumerator.GetAddressOf()))) ||
        FAILED(enumerator->EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE, &endpoints)) ||
        FAILED(endpoints->GetCount(&count))) {
        return false;
    }
    for (UINT index = 0; index < count; ++index) {
        ComPtr<IMMDevice> endpoint;
        if (SUCCEEDED(endpoints->Item(index, &endpoint)) && hasActiveSession(endpoint.Get())) {
            return true;
        }
    }
    return false;
}
} // namespace

extern "C" bool lumen_windows_capture_is_active(void) {
    const HRESULT initialized = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(initialized)) return false;
    const bool active = scanCaptureEndpoints();
    CoUninitialize();
    return active;
}
