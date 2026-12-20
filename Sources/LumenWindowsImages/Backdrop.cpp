#include "LumenWindowsImages.h"

#include <windows.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>

using Microsoft::WRL::ComPtr;

namespace {
HBITMAP loadBackdrop(const wchar_t *path) {
    ComPtr<IWICImagingFactory> factory;
    ComPtr<IWICBitmapDecoder> decoder;
    ComPtr<IWICBitmapFrameDecode> frame;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(factory.GetAddressOf()))) ||
        FAILED(factory->CreateDecoderFromFilename(path, nullptr, GENERIC_READ,
                                                  WICDecodeMetadataCacheOnDemand, &decoder)) ||
        FAILED(decoder->GetFrame(0, &frame))) {
        return nullptr;
    }
    UINT width = 0, height = 0;
    if (FAILED(frame->GetSize(&width, &height)) || !width || !height) return nullptr;

    constexpr UINT maximumSide = 2560;
    const UINT longest = (std::max)(width, height);
    IWICBitmapSource *source = frame.Get();
    ComPtr<IWICBitmapScaler> scaler;
    if (longest > maximumSide) {
        width = (std::max)(1u, static_cast<UINT>(uint64_t{width} * maximumSide / longest));
        height = (std::max)(1u, static_cast<UINT>(uint64_t{height} * maximumSide / longest));
        if (FAILED(factory->CreateBitmapScaler(&scaler)) ||
            FAILED(scaler->Initialize(frame.Get(), width, height, WICBitmapInterpolationModeFant))) {
            return nullptr;
        }
        source = scaler.Get();
    }

    ComPtr<IWICFormatConverter> converter;
    if (FAILED(factory->CreateFormatConverter(&converter)) ||
        FAILED(converter->Initialize(source, GUID_WICPixelFormat32bppPBGRA,
                                     WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom))) {
        return nullptr;
    }
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = static_cast<LONG>(width);
    info.bmiHeader.biHeight = -static_cast<LONG>(height);
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void *storage = nullptr;
    HBITMAP bitmap = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &storage, nullptr, 0);
    if (!bitmap) return nullptr;
    auto *pixels = static_cast<BYTE *>(storage);
    const UINT bytes = width * height * 4;
    if (FAILED(converter->CopyPixels(nullptr, width * 4, bytes, pixels))) {
        DeleteObject(bitmap);
        return nullptr;
    }
    // Dim once so that white countdown text is readable over light photographs.
    for (UINT offset = 0; offset < bytes; offset += 4) {
        for (UINT channel = 0; channel < 3; ++channel) {
            pixels[offset + channel] = static_cast<BYTE>(pixels[offset + channel] * 2 / 5);
        }
    }
    return bitmap;
}
} // namespace

extern "C" void *lumen_windows_load_backdrop(const uint16_t *path) {
    if (!path) return nullptr;
    const HRESULT initialized = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (FAILED(initialized) && initialized != RPC_E_CHANGED_MODE) return nullptr;
    auto bitmap = loadBackdrop(reinterpret_cast<const wchar_t *>(path));
    if (SUCCEEDED(initialized)) CoUninitialize();
    return bitmap;
}
