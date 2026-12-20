#include "LumenWindowsLocation.h"

#define NOMINMAX
#include <windows.h>
#include <asyncinfo.h>
#include <roapi.h>
#include <winstring.h>
#include <windows.devices.geolocation.h>
#include <wrl/client.h>

#include <chrono>
#include <cmath>
#include <new>

namespace {
namespace geo = ABI::Windows::Devices::Geolocation;
namespace foundation = ABI::Windows::Foundation;
using Microsoft::WRL::ComPtr;
using Clock = std::chrono::steady_clock;

constexpr std::chrono::seconds pendingPollInterval{1};
constexpr std::chrono::seconds statusPollInterval{5};
constexpr std::chrono::minutes retryInterval{1};
constexpr std::chrono::minutes refreshInterval{15};
constexpr long long ticksPerSecond = 10000000;
constexpr foundation::TimeSpan maximumFixAge{60 * ticksPerSecond};
constexpr foundation::TimeSpan fixTimeout{15 * ticksPerSecond};

template <typename Operation>
AsyncStatus asyncStatus(const ComPtr<Operation>& operation) {
    ComPtr<IAsyncInfo> info;
    AsyncStatus status;
    if (FAILED(operation.As(&info)) || FAILED(info->get_Status(&status))) {
        return AsyncStatus::Error;
    }
    return status;
}

template <typename Operation>
void cancel(ComPtr<Operation>& operation) {
    ComPtr<IAsyncInfo> info;
    if (operation && SUCCEEDED(operation.As(&info))) {
        info->Cancel();
    }
    operation.Reset();
}

HRESULT locatorClass(HSTRING_HEADER* storage, HSTRING* name) {
    static constexpr wchar_t className[] = L"Windows.Devices.Geolocation.Geolocator";
    return WindowsCreateStringReference(className, ARRAYSIZE(className) - 1, storage, name);
}

bool appIsForeground() {
    DWORD owner = 0;
    const HWND foreground = GetForegroundWindow();
    return foreground && GetWindowThreadProcessId(foreground, &owner) && owner == GetCurrentProcessId();
}

bool capturePosition(geo::IGeoposition* position, geo::BasicGeoposition& coordinates) {
    ComPtr<geo::IGeocoordinate> coordinate;
    ComPtr<geo::IGeocoordinateWithPoint> withPoint;
    ComPtr<geo::IGeopoint> point;
    double accuracy;
    return position && SUCCEEDED(position->get_Coordinate(coordinate.GetAddressOf())) && coordinate &&
        SUCCEEDED(coordinate->get_Accuracy(&accuracy)) && std::isfinite(accuracy) && accuracy >= 0 &&
        SUCCEEDED(coordinate.As(&withPoint)) && SUCCEEDED(withPoint->get_Point(point.GetAddressOf())) &&
        point && SUCCEEDED(point->get_Position(&coordinates)) &&
        coordinates.Latitude >= -90 && coordinates.Latitude <= 90 &&
        coordinates.Longitude >= -180 && coordinates.Longitude <= 180;
}
} // namespace

struct LumenWindowsLocation {
    ComPtr<foundation::IAsyncOperation<geo::GeolocationAccessStatus>> permission;
    ComPtr<geo::IGeolocator> locator;
    ComPtr<foundation::IAsyncOperation<geo::Geoposition*>> fix;
    geo::BasicGeoposition coordinates{};
    Clock::time_point nextPoll = Clock::time_point::min();
    Clock::time_point nextFix = Clock::time_point::min();
    bool hasCoordinates = false;
    bool retryInForeground = false;

    bool requestAccess() {
        HSTRING_HEADER storage;
        HSTRING name;
        ComPtr<geo::IGeolocatorStatics> factory;
        return SUCCEEDED(locatorClass(&storage, &name)) &&
            SUCCEEDED(RoGetActivationFactory(name, IID_PPV_ARGS(factory.GetAddressOf()))) &&
            SUCCEEDED(factory->RequestAccessAsync(permission.GetAddressOf())) && permission;
    }

    void checkPermission() {
        const auto status = asyncStatus(permission);
        if (status == AsyncStatus::Started) return;

        auto access = geo::GeolocationAccessStatus_Unspecified;
        if (status == AsyncStatus::Completed && FAILED(permission->GetResults(&access))) {
            access = geo::GeolocationAccessStatus_Unspecified;
        }
        permission.Reset();
        if (access == geo::GeolocationAccessStatus_Unspecified) return;
        retryInForeground = false;
        if (access != geo::GeolocationAccessStatus_Allowed) return;

        HSTRING_HEADER storage;
        HSTRING name;
        ComPtr<IInspectable> instance;
        if (SUCCEEDED(locatorClass(&storage, &name)) &&
            SUCCEEDED(RoActivateInstance(name, instance.GetAddressOf()))) {
            instance.As(&locator);
        }
    }

    void update(Clock::time_point now) {
        if (permission) checkPermission();
        // A saved opt-in may start from the background, where consent UI is unavailable.
        if (!permission && retryInForeground && appIsForeground()) {
            retryInForeground = false;
            requestAccess();
        }
        if (!locator) return;

        geo::PositionStatus status;
        if (FAILED(locator->get_LocationStatus(&status)) || status == geo::PositionStatus_Disabled ||
            status == geo::PositionStatus_NotAvailable) {
            hasCoordinates = false;
            cancel(fix);
            nextFix = Clock::time_point::min();
            return;
        }
        if (status == geo::PositionStatus_NoData && hasCoordinates) {
            hasCoordinates = false;
            nextFix = now + retryInterval;
        }

        if (fix) {
            const auto result = asyncStatus(fix);
            if (result == AsyncStatus::Started) return;

            ComPtr<geo::IGeoposition> position;
            hasCoordinates = result == AsyncStatus::Completed &&
                SUCCEEDED(fix->GetResults(position.GetAddressOf())) &&
                capturePosition(position.Get(), coordinates);
            fix.Reset();
            nextFix = now + (hasCoordinates ? refreshInterval : retryInterval);
        }

        if (now >= nextFix) {
            if (FAILED(locator->GetGeopositionAsyncWithAgeAndTimeout(maximumFixAge, fixTimeout,
                                                                    fix.GetAddressOf()))) {
                hasCoordinates = false;
                fix.Reset();
                nextFix = now + retryInterval;
            }
        }
    }

    ~LumenWindowsLocation() {
        cancel(fix);
        cancel(permission);
        locator.Reset();
    }
};

LumenWindowsLocation *lumen_windows_location_start(void) {
    auto* location = new (std::nothrow) LumenWindowsLocation;
    if (!location) return nullptr;
    // The caller owns this STA until stop, including when permission was denied.
    if (FAILED(RoInitialize(RO_INIT_SINGLETHREADED))) {
        delete location;
        return nullptr;
    }
    location->retryInForeground = !appIsForeground();
    if (location->requestAccess() || location->retryInForeground) return location;

    lumen_windows_location_stop(location);
    return nullptr;
}

void lumen_windows_location_stop(LumenWindowsLocation *location) {
    if (!location) return;
    delete location;
    RoUninitialize();
}

bool lumen_windows_location_read(LumenWindowsLocation *location, double *latitude, double *longitude) {
    if (!location || !latitude || !longitude) return false;

    const auto now = Clock::now();
    if (now >= location->nextPoll) {
        location->update(now);
        location->nextPoll = now + (location->permission || location->fix ? pendingPollInterval : statusPollInterval);
    }
    if (!location->hasCoordinates) return false;

    *latitude = location->coordinates.Latitude;
    *longitude = location->coordinates.Longitude;
    return true;
}
