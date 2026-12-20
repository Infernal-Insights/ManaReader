#pragma once
// Offline Japanese OCR for speech balloons that the ordinary scan couldn't
// read. Only compiled for the Windows worker, which exits after one page.
#define ORT_API_MANUAL_INIT
#include <onnxruntime_cxx_api.h>
#include <chrono>
#include <fstream>
#include "manga_regions.h"

namespace manga {
// Separable bilinear sampling. Widen the triangle when shrinking a long
// column, so thin strokes survive downsampling to the encoder's input.
constexpr int side = 224;
template<class Read>
inline float sample(int i, int length, Read read) {
  const double scale = double(length) / side;
  const double center = (i + .5) * scale - .5;
  const double spread = std::max(1., scale);
  const int start = std::max(0, int(std::ceil(center - spread)));
  const int end = std::min(length - 1, int(std::floor(center + spread)));
  double sum = 0, total = 0;
  for (int j = start; j <= end; ++j) {
    const double weight = 1. - std::abs(j - center) / spread;
    sum += weight * read(j);
    total += weight;
  }
  return static_cast<float>(std::round(sum / total));
}

inline std::vector<float> prepare(const std::vector<uint8_t>& gray, int w, const Box& b) {
  std::vector<float> rows(b.height() * side);
  for (int y = 0; y < b.height(); ++y) {
    for (int x = 0; x < side; ++x) {
      rows[y * side + x] = sample(x, b.width(), [&](int j) {
        return gray[(b.y + y) * w + b.x + j];
      });
    }
  }
  constexpr int area = side * side;
  std::vector<float> rgb(3 * area);
  for (int y = 0; y < side; ++y) {
    for (int x = 0; x < side; ++x) {
      const float value = sample(y, b.height(), [&](int j) {
        return rows[j * side + x];
      }) / 127.5f - 1.f;
      const int i = y * side + x;
      rgb[i] = rgb[i + area] = rgb[i + 2 * area] = value;
    }
  }
  return rgb;
}

inline int rescue(const std::filesystem::path& dir, const std::vector<uint8_t>& gray,
                  int width, int height) {
  const auto boxes = find(gray, width, height);
  if (boxes.empty()) return 0;
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(35);
  const auto dll = LoadLibraryExW((dir / L"onnxruntime.dll").c_str(), nullptr,
      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!dll) return 2;
  const auto base = symbol<decltype(&OrtGetApiBase)>(dll, "OrtGetApiBase")();
  const auto api = base->GetApi(ORT_API_VERSION);
  if (!api) return 2;
  Ort::InitApi(api);
  std::ifstream vocab(dir / L"vocab.txt");
  std::vector<std::string> tokens;
  for (std::string line; std::getline(vocab, line);) tokens.push_back(line);
  if (tokens.size() != 6144 || tokens[2] != "[CLS]" || tokens[3] != "[SEP]") return 2;
  Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "manga");
  Ort::SessionOptions options;
  options.SetIntraOpNumThreads(4);
  options.SetInterOpNumThreads(1);
  options.AddConfigEntry("session.intra_op.allow_spinning", "0");
  Ort::Session encoder(env, (dir / L"encoder_model_uint8.onnx").c_str(), options);
  Ort::Session decoder(env, (dir / L"decoder_model_quantized.onnx").c_str(), options);
  auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
  const char* input[] = {"pixel_values"};
  const char* encOut[] = {"last_hidden_state"};
  const char* decIn[] = {"input_ids", "encoder_hidden_states"};
  const char* decOut[] = {"logits"};
  const int64_t shape[] = {1, 3, side, side};
  int attempts = 0;
  for (const auto& b : boxes) {
    if (++attempts > 12 || std::chrono::steady_clock::now() >= deadline) break;
    auto rgb = prepare(gray, width, b);
    auto tensor = Ort::Value::CreateTensor<float>(mem, rgb.data(), rgb.size(), shape, 4);
    auto encoded = encoder.Run(Ort::RunOptions{nullptr}, input, &tensor, 1, encOut, 1);
    Ort::Value inputs[] = {Ort::Value{nullptr}, std::move(encoded[0])};
    std::array<int64_t, 65> ids{2};
    std::string text;
    double score = 0;
    int glyphs = 0;
    for (int64_t n = 1; n <= 64; ++n) {
      if (std::chrono::steady_clock::now() >= deadline) return 0;
      const int64_t seq[] = {1, n};
      inputs[0] = Ort::Value::CreateTensor<int64_t>(mem, ids.data(), n, seq, 2);
      auto decoded = decoder.Run(Ort::RunOptions{nullptr}, decIn, inputs, 2, decOut, 1);
      if (decoded[0].GetTensorTypeAndShapeInfo().GetElementCount() != tokens.size() * n)
        return 3;
      const auto logits = decoded[0].GetTensorData<float>() + (n - 1) * tokens.size();
      const auto best = std::max_element(logits, logits + tokens.size());
      const auto id = best - logits;
      if (id == 3) {
        // Never report truncated text, a special token or an unfinished loop.
        if (glyphs > 0 && std::isfinite(score)) {
          std::cout << b.x << '\t' << b.y << '\t' << b.width() << '\t' << b.height()
                    << '\t' << width << '\t' << height << '\t' << std::lround(score * 100 / glyphs)
                    << '\t' << (b.height() >= b.width() * .9) << '\t' << text << '\n';
        }
        break;
      }
      ids[n] = id;
      // The decoder normally echoes the start token once. It carries no
      // evidence about the text and must not boost a short reply's score.
      if (n == 1 && id == 2) continue;
      if (id < 15 || tokens[id].find_first_of("\t\r\n") != std::string::npos) break;
      ++glyphs;
      double mass = 0;
      for (size_t j = 0; j < tokens.size(); ++j) mass += std::exp(logits[j] - *best);
      score += 1. / mass;
      text += tokens[id];
    }
  }
  return 0;
}
}  // namespace manga
