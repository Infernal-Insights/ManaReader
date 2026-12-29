#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {
// Serialize just window creation. Simultaneous Explorer launches must not
// create two writers to the same library while the first engine starts.
class StartupLock {
 public:
  StartupLock()
      : mutex_(CreateMutexW(nullptr, FALSE,
                            L"Local\\InfernalInsights.ManaReader.Startup")) {}
  bool Acquire() {
    const DWORD wait = WaitForSingleObject(mutex_, 30000);
    locked_ = wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED;
    return locked_;
  }
  ~StartupLock() {
    if (locked_) ReleaseMutex(mutex_);
    if (mutex_) CloseHandle(mutex_);
  }
 private:
  HANDLE mutex_;
  bool locked_ = false;
};

bool Activate(HWND window, std::vector<std::string>& arguments) {
  if (IsIconic(window)) ShowWindowAsync(window, SW_RESTORE);
  SetForegroundWindow(window);
  // A document always takes precedence over the Mana Server shortcut.
  std::string reader = "--reader";
  std::string* launch = &reader;
  for (auto& arg : arguments) {
    if (arg == "--manaserver" || arg == "--manashelf") launch = &arg;
    if (!arg.empty() && arg.front() != '-') {
      launch = &arg;
      break;
    }
  }
  COPYDATASTRUCT data{FlutterWindow::kOpenDocument,
                      static_cast<DWORD>(launch->size()), launch->data()};
  DWORD_PTR accepted = 0;
  return SendMessageTimeoutW(window, WM_COPYDATA, 0,
                             reinterpret_cast<LPARAM>(&data),
                             SMTO_ABORTIFHUNG | SMTO_BLOCK, 10000, &accepted) &&
         accepted != 0;
}
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  flutter::DartProject project(L"data");
  auto arguments = GetCommandLineArguments();
  project.set_dart_entrypoint_arguments(arguments);
  FlutterWindow window(project);
  {
    StartupLock lock;
    if (!lock.Acquire()) return EXIT_FAILURE;
    if (HWND existing = FindWindowW(Win32Window::kWindowClassName, nullptr)) {
      if (Activate(existing, arguments)) return EXIT_SUCCESS;
      MessageBoxW(nullptr, L"Mana Reader is busy. Please try opening the book again.",
                  L"Mana Reader", MB_OK | MB_ICONWARNING);
      return EXIT_FAILURE;
    }
    ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (!window.Create(L"Mana Reader", {10, 10}, {1280, 720})) {
      ::CoUninitialize();
      return EXIT_FAILURE;
    }
    window.SetQuitOnClose(true);
  }

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
