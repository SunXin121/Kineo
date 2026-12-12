#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <cstdlib>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

std::wstring TrimWhitespace(const std::wstring& input) {
  size_t start = 0;
  while (start < input.size() && input[start] <= L' ') {
    ++start;
  }
  size_t end = input.size();
  while (end > start && input[end - 1] <= L' ') {
    --end;
  }
  return input.substr(start, end - start);
}

std::wstring ToLowerAscii(const std::wstring& input) {
  std::wstring out;
  out.reserve(input.size());
  for (wchar_t ch : input) {
    if (ch >= L'A' && ch <= L'Z') {
      out.push_back(static_cast<wchar_t>(ch - L'A' + L'a'));
    } else {
      out.push_back(ch);
    }
  }
  return out;
}

std::wstring ReadWindowsEnvVar(const wchar_t* name) {
  const DWORD needed = ::GetEnvironmentVariableW(name, nullptr, 0);
  if (needed == 0) {
    return std::wstring();
  }
  std::wstring buffer(static_cast<size_t>(needed), L'\0');
  const DWORD written = ::GetEnvironmentVariableW(name, buffer.data(), needed);
  if (written == 0 || written >= needed) {
    return std::wstring();
  }
  buffer.resize(static_cast<size_t>(written));
  return buffer;
}

std::string WideToUtf8(const std::wstring& input) {
  if (input.empty()) {
    return std::string();
  }
  const int needed = ::WideCharToMultiByte(
      CP_UTF8, 0, input.data(), static_cast<int>(input.size()), nullptr, 0,
      nullptr, nullptr);
  if (needed <= 0) {
    return std::string();
  }
  std::string out(static_cast<size_t>(needed), '\0');
  const int written = ::WideCharToMultiByte(
      CP_UTF8, 0, input.data(), static_cast<int>(input.size()), out.data(),
      needed, nullptr, nullptr);
  if (written <= 0) {
    return std::string();
  }
  out.resize(static_cast<size_t>(written));
  return out;
}

// Ensures loopback addresses bypass HTTP_PROXY / HTTPS_PROXY before the Dart VM
// and libmpv initialize, so local 127.0.0.1 stream proxies (/hls.m3u8 and
// /s/<token>/...) are never routed into local proxy tools (HTTP 502).
void EnsureLoopbackNoProxy() {
  const std::wstring existing = ReadWindowsEnvVar(L"NO_PROXY");
  std::vector<std::wstring> entries;
  std::vector<std::wstring> seen_lower;

  size_t pos = 0;
  while (pos <= existing.size()) {
    const size_t comma = existing.find(L',', pos);
    const size_t end = (comma == std::wstring::npos) ? existing.size() : comma;
    const std::wstring token = TrimWhitespace(existing.substr(pos, end - pos));
    if (!token.empty()) {
      if (token == L"*") {
        entries.clear();
        entries.push_back(L"*");
        seen_lower.clear();
        seen_lower.push_back(L"*");
        break;
      }
      const std::wstring lower = ToLowerAscii(token);
      if (std::find(seen_lower.begin(), seen_lower.end(), lower) ==
          seen_lower.end()) {
        seen_lower.push_back(lower);
        entries.push_back(token);
      }
    }
    if (comma == std::wstring::npos) {
      break;
    }
    pos = comma + 1;
  }

  if (seen_lower.empty() || seen_lower[0] != L"*") {
    const wchar_t* const kRequired[] = {L"localhost", L"127.0.0.1", L"::1"};
    for (const wchar_t* host : kRequired) {
      const std::wstring lower = ToLowerAscii(host);
      if (std::find(seen_lower.begin(), seen_lower.end(), lower) ==
          seen_lower.end()) {
        seen_lower.push_back(lower);
        entries.push_back(host);
      }
    }
  }

  std::wstring merged;
  for (size_t i = 0; i < entries.size(); ++i) {
    if (i > 0) {
      merged.push_back(L',');
    }
    merged.append(entries[i]);
  }

  ::SetEnvironmentVariableW(L"NO_PROXY", merged.c_str());
  ::_wputenv_s(L"no_proxy", merged.c_str());
  ::_wputenv_s(L"NO_PROXY", merged.c_str());

  HMODULE msvcrt = ::GetModuleHandleW(L"msvcrt.dll");
  if (msvcrt != nullptr) {
    using PutenvFn = int(__cdecl*)(const char*);
    auto putenv_fn =
        reinterpret_cast<PutenvFn>(::GetProcAddress(msvcrt, "_putenv"));
    if (putenv_fn != nullptr) {
      const std::string utf8 = WideToUtf8(merged);
      if (!utf8.empty()) {
        const std::string lower_pair = "no_proxy=" + utf8;
        const std::string upper_pair = "NO_PROXY=" + utf8;
        putenv_fn(lower_pair.c_str());
        putenv_fn(upper_pair.c_str());
      }
    }
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  EnsureLoopbackNoProxy();

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 780);
  if (!window.Create(L"Kineo", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
