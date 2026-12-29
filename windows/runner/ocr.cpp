// Isolate the optional Windows OCR engine from the reader. One bounded page
// arrives on stdin and only the recognized lines leave on stdout.
#include <fcntl.h>
#include <io.h>
#include <array>
#include "manga_regions.h"
#include <iostream>
#include <filesystem>
#include <vector>
#include <memory>
#include <stdexcept>
#include <windows.h>
#include <string>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

// Keep all native recognition in this short-lived worker. Resolve only the
// bundled x64 library and its own dependencies, never a DLL from PATH.
template <typename T>
static T symbol(HMODULE mod, const char* name) {
  const auto fn = GetProcAddress(mod, name);
  if (!fn) throw std::runtime_error("Missing OCR function");
  return reinterpret_cast<T>(fn);
}

#ifdef MANA_MANGA_OCR
#include "manga_neural.h"
#endif

static int offline(const winrt::Windows::Graphics::Imaging::BitmapDecoder& decoder, int layout) {
  using namespace winrt::Windows::Graphics::Imaging;
  std::array<wchar_t, 32768> exe{};
  const auto n = GetModuleFileNameW(nullptr, exe.data(), static_cast<DWORD>(exe.size()));
  if (!n || n >= exe.size()) return 2;
  const auto dir = std::filesystem::path(exe.data()).parent_path() / L"data" / L"ocr";
  const auto width = static_cast<int>(decoder.PixelWidth());
  const auto height = static_cast<int>(decoder.PixelHeight());
  auto pixels = decoder.GetPixelDataAsync(BitmapPixelFormat::Bgra8,
      BitmapAlphaMode::Ignore, BitmapTransform(), ExifOrientationMode::IgnoreExifOrientation,
      ColorManagementMode::DoNotColorManage).get().DetachPixelData();
  if (pixels.size() != static_cast<size_t>(width) * height * 4) return 3;
  std::vector<unsigned char> gray(pixels.size() / 4);
  for (uint32_t i = 0; i < gray.size(); ++i) {
    gray[i] = static_cast<unsigned char>((29 * pixels[4*i] +
        150 * pixels[4*i+1] + 77 * pixels[4*i+2]) >> 8);
  }
  if (layout == -2) {
#ifdef MANA_MANGA_OCR
    return manga::rescue(dir / L"manga", gray, width, height);
#else
    return 2;
#endif
  }
  const auto mod = LoadLibraryExW((dir / L"tesseract50.dll").c_str(), nullptr,
      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!mod) return 2;
  using Free = void (*)(void*);
  std::unique_ptr<void, Free> api(symbol<void* (*)()>(mod,"TessBaseAPICreate")(),
      symbol<Free>(mod,"TessBaseAPIDelete"));
  const auto init = symbol<int (*)(void*,const char*,const char*)>(mod,"TessBaseAPIInit3");
  // A selected bubble is one text block. Prefer the corresponding script
  // model and avoid mixing English OCR into narrow vertical columns.
  const auto languages = (layout == 5 || layout == -1) ? "jpn_vert+jpn" :
                         layout == 6 ? "jpn" : "jpn+jpn_vert+eng";
  // Tesseract expects UTF-8 bytes through its C interface.
  const auto utf8 = dir.u8string();
  if (!api || init(api.get(), reinterpret_cast<const char*>(utf8.c_str()), languages)) return 2;
  if (layout == -1) {
    const auto mode=symbol<void (*)(void*,int)>(mod,"TessBaseAPISetPageSegMode");
    const auto set=symbol<void (*)(void*,const unsigned char*,int,int,int,int)>(mod,"TessBaseAPISetImage");
    const auto read=symbol<char* (*)(void*)>(mod,"TessBaseAPIGetUTF8Text");
    const auto confidence=symbol<int (*)(void*)>(mod,"TessBaseAPIMeanTextConf");
    const auto release=symbol<void (*)(char*)>(mod,"TessDeleteText");
    for(const auto& b:manga::find(gray,width,height)) {
      int w=0,h=0;
      const auto pixels=manga::crop(gray,width,b,w,h);
      const bool vertical=b.height()>=b.width()*.9;
      mode(api.get(),vertical?5:6);
      set(api.get(),pixels.data(),w,h,1,w);
      std::unique_ptr<char,void (*)(char*)> text(read(api.get()),release);
      if(!text)continue;
      std::string line(text.get());
      if(line.empty()||line.size()>8192)continue;
      for(auto& ch:line) if(static_cast<unsigned char>(ch)<32) ch=' ';
      std::cout<<b.x<<'\t'<<b.y<<'\t'<<b.width()<<'\t'<<b.height()<<'\t'
               <<width<<'\t'<<height<<'\t'<<confidence(api.get())<<'\t'
               <<(vertical?1:0)<<'\t'<<line<<'\n';
    }
    return 0;
  }
  symbol<void (*)(void*,int)>(mod,"TessBaseAPISetPageSegMode")(api.get(),layout);
  symbol<void (*)(void*,const unsigned char*,int,int,int,int)>(mod,"TessBaseAPISetImage")(
      api.get(), gray.data(),width,height,1,width);
  using ReleaseText = void (*)(char*);
  std::unique_ptr<char, ReleaseText> result(
      symbol<char* (*)(void*)>(mod,"TessBaseAPIGetUTF8Text")(api.get()),
      symbol<ReleaseText>(mod,"TessDeleteText"));
  if (!result) return 1;
  std::cout << result.get();
  return 0;
}

int main(int argc, char** argv) {
  using namespace winrt::Windows;
  try {
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
    // The English switch lets developers test the same pipeline without
    // the optional Japanese language pack. Mana Server requests Japanese.
    const bool english = argc == 2 && std::string(argv[1]) == "--english";
    const auto engine = Media::Ocr::OcrEngine::TryCreateFromLanguage(
        Globalization::Language(english ? L"en-US" : L"ja-JP"));
    if (!engine && english) return 2;
    _setmode(_fileno(stdin), _O_BINARY);
    Storage::Streams::InMemoryRandomAccessStream stream;
    Storage::Streams::DataWriter writer(stream);
    std::array<uint8_t, 32768> data{};
    while (std::cin) {
      std::cin.read(reinterpret_cast<char*>(data.data()), data.size());
      const auto n = static_cast<uint32_t>(std::cin.gcount());
      if (writer.UnstoredBufferLength() + n > (12u << 20)) return 3;
      if (n) writer.WriteBytes(winrt::array_view<const uint8_t>(data.data(), n));
    }
    writer.StoreAsync().get();
    writer.DetachStream();
    stream.Seek(0);
    const auto decoder = Graphics::Imaging::BitmapDecoder::CreateAsync(stream).get();
    if (static_cast<uint64_t>(decoder.PixelWidth()) * decoder.PixelHeight() > 8000000) return 3;
    if (argc == 2 && std::string(argv[1]) == "--rescue") return offline(decoder, -2);
    if (argc == 2 && std::string(argv[1]) == "--bubbles") return offline(decoder, -1);
    if (argc == 2 && std::string(argv[1]) == "--vertical") return offline(decoder, 5);
    if (argc == 2 && std::string(argv[1]) == "--horizontal") return offline(decoder, 6);
    if (!engine) return offline(decoder, 3);
    const auto bitmap = decoder.GetSoftwareBitmapAsync(
        Graphics::Imaging::BitmapPixelFormat::Bgra8,
        Graphics::Imaging::BitmapAlphaMode::Premultiplied).get();
    const auto result = engine.RecognizeAsync(bitmap).get();
    for (const auto& line : result.Lines()) {
      std::cout << winrt::to_string(line.Text()) << '\n';
    }
    return 0;
  } catch (const winrt::hresult_error& error) {
    std::cerr << "Windows decoder or OCR error " << error.code().value;
    return 1;
  } catch (...) {
    return 1;
  }
}
