#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <cstdint>
#include <cwctype>
#include <iomanip>
#include <sstream>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kWindowTitle[] = L"ModernSparkle";

std::wstring BuildSingleInstanceKey(
    const std::vector<std::string>& args) {
  std::wstring scope;
  for (size_t i = 0; i < args.size(); ++i) {
    if (args[i] == "--home" && i + 1 < args.size()) {
      int n = ::MultiByteToWideChar(CP_UTF8, 0, args[i + 1].c_str(), -1,
                                    nullptr, 0);
      if (n > 1) {
        scope.resize(static_cast<size_t>(n - 1));
        ::MultiByteToWideChar(CP_UTF8, 0, args[i + 1].c_str(), -1,
                              scope.data(), n);
      }
      break;
    }
    const std::string prefix = "--home=";
    if (args[i].rfind(prefix, 0) == 0) {
      std::string val = args[i].substr(prefix.size());
      int n = ::MultiByteToWideChar(CP_UTF8, 0, val.c_str(), -1, nullptr, 0);
      if (n > 1) {
        scope.resize(static_cast<size_t>(n - 1));
        ::MultiByteToWideChar(CP_UTF8, 0, val.c_str(), -1, scope.data(), n);
      }
      break;
    }
  }
  if (scope.empty()) {
    wchar_t buf[32768];
    DWORD len = ::GetEnvironmentVariableW(L"CFW_MODERN_HOME", buf,
                                          static_cast<DWORD>(std::size(buf)));
    if (len > 0 && len < std::size(buf)) {
      scope.assign(buf, len);
    } else {
      scope = L"default";
    }
  }
  std::transform(scope.begin(), scope.end(), scope.begin(), [](wchar_t ch) {
    return static_cast<wchar_t>(ch == L'/' ? L'\\' : std::towlower(ch));
  });
  while (scope.size() > 1 && scope.back() == L'\\') {
    scope.pop_back();
  }
  uint64_t hash = 14695981039346656037ULL;
  for (wchar_t ch : scope) {
    hash ^= static_cast<uint64_t>(ch);
    hash *= 1099511628211ULL;
  }
  std::wostringstream oss;
  oss << L"Local\\ModernSparkle_SI_" << std::hex << std::setw(16)
      << std::setfill(L'0') << hash;
  return oss.str();
}

struct FindWindowByPropCtx {
  const wchar_t* prop;
  HWND found;
};

BOOL CALLBACK FindWindowByPropProc(HWND hwnd, LPARAM lparam) {
  auto* ctx = reinterpret_cast<FindWindowByPropCtx*>(lparam);
  if (::GetPropW(hwnd, ctx->prop) != nullptr) {
    ctx->found = hwnd;
    return FALSE;
  }
  return TRUE;
}

void ActivateExistingWindow(const std::wstring& key) {
  FindWindowByPropCtx ctx{key.c_str(), nullptr};
  ::EnumWindows(FindWindowByPropProc, reinterpret_cast<LPARAM>(&ctx));
  HWND target = ctx.found;
  if (!target) {
    target = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", kWindowTitle);
  }
  if (target) {
    if (::IsIconic(target) || !::IsWindowVisible(target)) {
      ::ShowWindow(target, SW_RESTORE);
    } else {
      ::ShowWindow(target, SW_SHOW);
    }
    ::SetForegroundWindow(target);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::vector<std::string> command_line_arguments;
  std::vector<std::string> pending_entrypoint_arguments =
      GetCommandLineArguments();
  bool disable_impeller = false;
  // `--no-impeller` forces the Skia GL backend instead of Impeller. It is a
  // diagnostics/perf switch consumed here, never forwarded to Dart.
  for (const auto& arg : pending_entrypoint_arguments) {
    if (arg == "--no-impeller") {
      disable_impeller = true;
      continue;
    }
    command_line_arguments.push_back(arg);
  }

  const std::wstring instance_key = BuildSingleInstanceKey(command_line_arguments);
  HANDLE instance_mutex = ::CreateMutexW(nullptr, TRUE, instance_key.c_str());
  if (instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    ActivateExistingWindow(instance_key);
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  if (disable_impeller) {
    project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(850, 610);
  if (!window.Create(kWindowTitle, origin, size)) {
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
    return EXIT_FAILURE;
  }
  HWND hwnd = window.GetHandle();
  if (hwnd != nullptr) {
    ::SetPropW(hwnd, instance_key.c_str(), reinterpret_cast<HANDLE>(1));
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (hwnd != nullptr) {
    ::RemovePropW(hwnd, instance_key.c_str());
  }
  // Dispose the engine and its COM-backed plugins before releasing the apartment.
  window.Destroy();
  ::CoUninitialize();
  if (instance_mutex != nullptr) {
    ::CloseHandle(instance_mutex);
  }
  return EXIT_SUCCESS;
}
