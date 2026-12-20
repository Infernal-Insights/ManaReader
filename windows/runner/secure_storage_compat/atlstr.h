#pragma once

// flutter_secure_storage_windows only uses these two ATL conversion helpers
// for Credential Manager names. Match their default Windows ANSI code page.
#include <windows.h>
#include <string>
#include <vector>

class CA2W {
  std::vector<wchar_t> buffer_;

 public:
  explicit CA2W(const char* value) {
    const int count = MultiByteToWideChar(CP_ACP, 0, value, -1, nullptr, 0);
    buffer_.resize(count > 0 ? count : 1);
    m_psz = buffer_.data();
    if (count > 0) {
      MultiByteToWideChar(CP_ACP, 0, value, -1, m_psz, count);
    }
  }
  CA2W(const CA2W&) = delete;
  CA2W& operator=(const CA2W&) = delete;
  wchar_t* m_psz;
};

inline std::string CW2A(const wchar_t* value) {
  const int count = WideCharToMultiByte(CP_ACP, 0, value, -1, nullptr, 0,
                                        nullptr, nullptr);
  if (count <= 1) return {};
  std::string text(count, '\0');
  WideCharToMultiByte(CP_ACP, 0, value, -1, text.data(), count,
                      nullptr, nullptr);
  text.pop_back();
  return text;
}
