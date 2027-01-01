#include "pictures.h"

#include <shellapi.h>
#include <shlwapi.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstring>

namespace pictures {

namespace {

using Microsoft::WRL::ComPtr;

constexpr UINT kLongestSide = 2560;

// A screenshot stays sharp as PNG. Beyond this size it is more of a photo.
constexpr size_t kLargestPng = 2 << 20;

// Where a file says how it has to be turned.
constexpr const wchar_t* kTurned[] = {L"/app1/ifd/{ushort=274}",
                                      L"/ifd/{ushort=274}"};

WICBitmapTransformOptions Turn(IWICBitmapFrameDecode* frame) {
  ComPtr<IWICMetadataQueryReader> reader;
  if (FAILED(frame->GetMetadataQueryReader(&reader))) {
    return WICBitmapTransformRotate0;
  }
  for (const wchar_t* place : kTurned) {
    PROPVARIANT value;
    PropVariantInit(&value);
    const bool found = SUCCEEDED(reader->GetMetadataByName(place, &value)) &&
                       value.vt == VT_UI2;
    const USHORT turned = found ? value.uiVal : 1;
    PropVariantClear(&value);
    if (!found) {
      continue;
    }
    // Windows mirrors first and turns then.
    switch (turned) {
      case 2:
        return WICBitmapTransformFlipHorizontal;
      case 3:
        return WICBitmapTransformRotate180;
      case 4:
        return WICBitmapTransformFlipVertical;
      case 5:
        return static_cast<WICBitmapTransformOptions>(
            WICBitmapTransformRotate270 | WICBitmapTransformFlipHorizontal);
      case 6:
        return WICBitmapTransformRotate90;
      case 7:
        return static_cast<WICBitmapTransformOptions>(
            WICBitmapTransformRotate90 | WICBitmapTransformFlipHorizontal);
      case 8:
        return WICBitmapTransformRotate270;
      default:
        return WICBitmapTransformRotate0;
    }
  }
  return WICBitmapTransformRotate0;
}

// Colours of other screens and cameras as those of an ordinary screen. Without this
// they would change, because the profile does not get into the note.
ComPtr<IWICBitmapSource> UsualColours(IWICImagingFactory* factory,
                                      IWICBitmapFrameDecode* frame) {
  UINT count = 0;
  if (FAILED(frame->GetColorContexts(0, nullptr, &count)) || count == 0) {
    return nullptr;
  }
  std::vector<ComPtr<IWICColorContext>> own(count);
  std::vector<IWICColorContext*> list;
  for (auto& context : own) {
    if (FAILED(factory->CreateColorContext(&context))) {
      return nullptr;
    }
    list.push_back(context.Get());
  }
  ComPtr<IWICColorContext> usual;
  ComPtr<IWICColorTransform> transform;
  if (FAILED(frame->GetColorContexts(count, list.data(), &count)) ||
      FAILED(factory->CreateColorContext(&usual)) ||
      FAILED(usual->InitializeFromExifColorSpace(1)) ||
      FAILED(factory->CreateColorTransformer(&transform)) ||
      FAILED(transform->Initialize(frame, list[0], usual.Get(),
                                   GUID_WICPixelFormat32bppBGRA))) {
    return nullptr;
  }
  ComPtr<IWICBitmapSource> result;
  transform.As(&result);
  return result;
}

bool HasAlpha(IWICImagingFactory* factory, IWICBitmapFrameDecode* frame) {
  WICPixelFormatGUID format;
  ComPtr<IWICComponentInfo> info;
  ComPtr<IWICPixelFormatInfo2> details;
  BOOL transparent = FALSE;
  if (FAILED(frame->GetPixelFormat(&format)) ||
      FAILED(factory->CreateComponentInfo(format, &info)) ||
      FAILED(info.As(&details)) ||
      FAILED(details->SupportsTransparency(&transparent))) {
    return false;
  }
  if (!transparent) {
    // The colours of a list may be transparent too.
    ComPtr<IWICPalette> palette;
    if (SUCCEEDED(factory->CreatePalette(&palette)) &&
        SUCCEEDED(frame->CopyPalette(palette.Get()))) {
      palette->HasAlpha(&transparent);
    }
  }
  return transparent != FALSE;
}

// Whether any pixel really lets something through. Many files only could.
bool IsTransparent(IWICBitmapSource* source) {
  UINT width = 0, height = 0;
  if (FAILED(source->GetSize(&width, &height))) {
    return true;
  }
  std::vector<BYTE> row(static_cast<size_t>(width) * 4);
  for (UINT y = 0; y < height; y++) {
    const WICRect rect{0, static_cast<INT>(y), static_cast<INT>(width), 1};
    if (FAILED(source->CopyPixels(&rect, width * 4,
                                  static_cast<UINT>(row.size()), row.data()))) {
      return true;
    }
    for (size_t x = 3; x < row.size(); x += 4) {
      if (row[x] != 255) {
        return true;
      }
    }
  }
  return false;
}

Bytes Encode(IWICImagingFactory* factory, IWICBitmapSource* source, bool jpeg) {
  ComPtr<IStream> stream;
  ComPtr<IWICBitmapEncoder> encoder;
  ComPtr<IWICBitmapFrameEncode> frame;
  ComPtr<IPropertyBag2> options;
  if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
      FAILED(factory->CreateEncoder(
          jpeg ? GUID_ContainerFormatJpeg : GUID_ContainerFormatPng, nullptr,
          &encoder)) ||
      FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
      FAILED(encoder->CreateNewFrame(&frame, &options))) {
    return {};
  }
  if (jpeg) {
    PROPBAG2 option = {};
    wchar_t name[] = L"ImageQuality";
    option.pstrName = name;
    VARIANT value;
    VariantInit(&value);
    value.vt = VT_R4;
    value.fltVal = 0.85f;
    options->Write(1, &option, &value);
  }
  UINT width = 0, height = 0;
  WICPixelFormatGUID format =
      jpeg ? GUID_WICPixelFormat24bppBGR : GUID_WICPixelFormat32bppBGRA;
  const WICPixelFormatGUID wanted = format;
  ComPtr<IWICBitmapSource> pixels;
  if (FAILED(frame->Initialize(options.Get())) ||
      FAILED(source->GetSize(&width, &height)) ||
      FAILED(frame->SetSize(width, height)) ||
      FAILED(frame->SetPixelFormat(&format)) || format != wanted ||
      FAILED(WICConvertBitmapSource(wanted, source, &pixels)) ||
      FAILED(frame->WriteSource(pixels.Get(), nullptr)) ||
      FAILED(frame->Commit()) || FAILED(encoder->Commit())) {
    return {};
  }
  STATSTG size;
  HGLOBAL memory;
  if (FAILED(stream->Stat(&size, STATFLAG_NONAME)) ||
      FAILED(GetHGlobalFromStream(stream.Get(), &memory))) {
    return {};
  }
  const auto* data = static_cast<const uint8_t*>(GlobalLock(memory));
  if (data == nullptr) {
    return {};
  }
  Bytes result(data, data + size.cbSize.QuadPart);
  GlobalUnlock(memory);
  return result;
}

Bytes FromDecoder(IWICImagingFactory* factory, IWICBitmapDecoder* decoder) {
  ComPtr<IWICBitmapFrameDecode> frame;
  GUID container;
  if (FAILED(decoder->GetFrame(0, &frame)) ||
      FAILED(decoder->GetContainerFormat(&container))) {
    return {};
  }
  const bool sharp = container == GUID_ContainerFormatPng ||
                     container == GUID_ContainerFormatBmp ||
                     container == GUID_ContainerFormatGif;
  bool alpha = HasAlpha(factory, frame.Get());

  ComPtr<IWICBitmapSource> source = UsualColours(factory, frame.Get());
  if (source == nullptr) {
    source = frame;
  }
  ComPtr<IWICBitmapSource> full;
  if (FAILED(WICConvertBitmapSource(GUID_WICPixelFormat32bppBGRA, source.Get(),
                                    &full))) {
    return {};
  }
  UINT width = 0, height = 0;
  if (FAILED(full->GetSize(&width, &height)) || width == 0 || height == 0) {
    return {};
  }
  const UINT longest = std::max(width, height);
  ComPtr<IWICBitmapSource> scaled = full;
  if (longest > kLongestSide) {
    const auto shorter = [longest](UINT side) {
      return std::max(1u, static_cast<UINT>(
                              (static_cast<uint64_t>(side) * kLongestSide +
                               longest / 2) /
                              longest));
    };
    ComPtr<IWICBitmapScaler> scaler;
    if (FAILED(factory->CreateBitmapScaler(&scaler)) ||
        FAILED(scaler->Initialize(full.Get(), shorter(width), shorter(height),
                                  WICBitmapInterpolationModeFant))) {
      return {};
    }
    scaled = scaler;
  }
  // Turning reads the pixels in another order than the file has them.
  ComPtr<IWICBitmap> held;
  if (FAILED(factory->CreateBitmapFromSource(scaled.Get(), WICBitmapCacheOnLoad,
                                             &held))) {
    return {};
  }
  ComPtr<IWICBitmapSource> upright = held;
  const auto turn = Turn(frame.Get());
  if (turn != WICBitmapTransformRotate0) {
    ComPtr<IWICBitmapFlipRotator> rotator;
    ComPtr<IWICBitmap> turned;
    if (FAILED(factory->CreateBitmapFlipRotator(&rotator)) ||
        FAILED(rotator->Initialize(held.Get(), turn)) ||
        FAILED(factory->CreateBitmapFromSource(
            rotator.Get(), WICBitmapCacheOnLoad, &turned))) {
      return {};
    }
    upright = turned;
  }

  alpha = alpha && IsTransparent(upright.Get());
  if (!sharp && !alpha) {
    return Encode(factory, upright.Get(), true);
  }
  Bytes png = Encode(factory, upright.Get(), false);
  return alpha || (!png.empty() && png.size() <= kLargestPng)
             ? png
             : Encode(factory, upright.Get(), true);
}

ComPtr<IWICImagingFactory> Factory() {
  ComPtr<IWICImagingFactory> factory;
  CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                   IID_PPV_ARGS(&factory));
  return factory;
}

Bytes Copy(HGLOBAL memory) {
  const auto* data = static_cast<const uint8_t*>(GlobalLock(memory));
  if (data == nullptr) {
    return {};
  }
  Bytes bytes(data, data + GlobalSize(memory));
  GlobalUnlock(memory);
  return bytes;
}

// A picture as Windows keeps it on the clipboard, with the head of a file before it.
Bytes AsFile(const Bytes& dib) {
  BITMAPINFOHEADER info;
  if (dib.size() < sizeof(info)) {
    return {};
  }
  std::memcpy(&info, dib.data(), sizeof(info));
  uint64_t start = info.biSize;
  if (info.biSize == sizeof(info) && info.biCompression == BI_BITFIELDS) {
    start += 12;
  }
  if (info.biBitCount <= 8) {
    start += 4ull * (info.biClrUsed != 0 ? info.biClrUsed
                                         : 1ull << info.biBitCount);
  }
  if (info.biSize < sizeof(info) || start >= dib.size()) {
    return {};
  }
  BITMAPFILEHEADER head = {};
  head.bfType = 0x4D42;
  head.bfSize = static_cast<DWORD>(sizeof(head) + dib.size());
  head.bfOffBits = static_cast<DWORD>(sizeof(head) + start);
  Bytes file(sizeof(head) + dib.size());
  std::memcpy(file.data(), &head, sizeof(head));
  std::memcpy(file.data() + sizeof(head), dib.data(), dib.size());
  return file;
}

}  // namespace

Pasted ReadClipboard(HWND window) {
  Pasted pasted;
  if (IsClipboardFormatAvailable(CF_UNICODETEXT)) {
    return pasted;
  }
  // Another program may be looking at it right now.
  bool open = false;
  for (int attempt = 0; !(open = OpenClipboard(window) != 0) && attempt < 5;
       attempt++) {
    Sleep(20);
  }
  if (!open) {
    return pasted;
  }
  const UINT png = RegisterClipboardFormatW(L"PNG");
  if (HANDLE files = GetClipboardData(CF_HDROP)) {
    const auto drop = static_cast<HDROP>(files);
    const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < count && i < 20; i++) {
      std::wstring path(DragQueryFileW(drop, i, nullptr, 0), L'\0');
      DragQueryFileW(drop, i, path.data(), static_cast<UINT>(path.size() + 1));
      pasted.files.push_back(path);
    }
  } else if (HANDLE file = GetClipboardData(png)) {
    pasted.picture = Copy(file);
  } else if (HANDLE dib = GetClipboardData(CF_DIB)) {
    pasted.picture = AsFile(Copy(dib));
  }
  CloseClipboard();
  return pasted;
}

Bytes Prepare(const Bytes& file) {
  const auto factory = Factory();
  ComPtr<IStream> stream;
  stream.Attach(
      SHCreateMemStream(file.data(), static_cast<UINT>(file.size())));
  ComPtr<IWICBitmapDecoder> decoder;
  if (factory == nullptr || stream == nullptr ||
      FAILED(factory->CreateDecoderFromStream(
          stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, &decoder))) {
    return {};
  }
  return FromDecoder(factory.Get(), decoder.Get());
}

Bytes PrepareFile(const std::wstring& path) {
  const auto factory = Factory();
  ComPtr<IWICBitmapDecoder> decoder;
  if (factory == nullptr ||
      FAILED(factory->CreateDecoderFromFilename(
          path.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand,
          &decoder))) {
    return {};
  }
  return FromDecoder(factory.Get(), decoder.Get());
}

}  // namespace pictures
