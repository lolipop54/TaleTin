#include <windows.h>
#include <wincodec.h>
#include <wrl/client.h>

// Called on a Dart worker isolate. All WIC objects belong to that COM apartment.
// Clip before scaling so the output buffer never contains an entire long strip.
namespace {
using Microsoft::WRL::ComPtr;
bool ReadBand(const wchar_t* path, int top, int bottom, int width, int height,
              BYTE* out) {
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICBitmapDecoder> decoder;
  ComPtr<IWICBitmapFrameDecode> frame;
  UINT w = 0;
  UINT h = 0;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateDecoderFromFilename(path, nullptr, GENERIC_READ,
          WICDecodeMetadataCacheOnDemand, &decoder)) ||
      FAILED(decoder->GetFrame(0, &frame)) ||
      FAILED(frame->GetSize(&w, &h)) || w > 1000000 ||
      static_cast<UINT>(bottom) > h) return false;

  const WICRect rect{0, top, static_cast<INT>(w), bottom - top};
  ComPtr<IWICBitmapClipper> clip;
  ComPtr<IWICBitmapScaler> scale;
  ComPtr<IWICFormatConverter> pixels;
  if (FAILED(factory->CreateBitmapClipper(&clip)) ||
      FAILED(clip->Initialize(frame.Get(), &rect)) ||
      FAILED(factory->CreateBitmapScaler(&scale)) ||
      FAILED(scale->Initialize(clip.Get(), width, height,
                               WICBitmapInterpolationModeLinear)) ||
      FAILED(factory->CreateFormatConverter(&pixels)) ||
      FAILED(pixels->Initialize(scale.Get(), GUID_WICPixelFormat32bppPRGBA,
               WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom))) {
    return false;
  }
  return SUCCEEDED(pixels->CopyPixels(nullptr, width * 4, width * height * 4, out));
}
}  // namespace

extern "C" __declspec(dllexport) int ReadPictureRegion(
    const wchar_t* path, int top, int bottom, int width, int height, BYTE* out) {
  if (!path || !out || top < 0 || bottom <= top || width < 1 || height < 1 ||
      width > 8192 || height > 8192 || width * height > 8388608) return 0;
  const HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) return 0;
  const bool ok = ReadBand(path, top, bottom, width, height, out);
  if (SUCCEEDED(hr)) CoUninitialize();
  return ok ? 1 : 0;
}
