#include "flutter_window.h"

#include <optional>
#include "resource.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 100;
constexpr int kHotKey = 301;
const UINT kTaskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");

bool SetStartup(bool enable) {
  HKEY key;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Run",
                    0, KEY_SET_VALUE, &key) != ERROR_SUCCESS) return false;
  LSTATUS status;
  if (enable) {
    wchar_t path[MAX_PATH]{};
    const DWORD n = GetModuleFileNameW(nullptr, path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) { RegCloseKey(key); return false; }
    std::wstring value = L"\"" + std::wstring(path) + L"\"";
    status = RegSetValueExW(key, L"Verlium", 0, REG_SZ,
        reinterpret_cast<const BYTE*>(value.c_str()),
        static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
  } else {
    status = RegDeleteValueW(key, L"Verlium");
    if (status == ERROR_FILE_NOT_FOUND) status = ERROR_SUCCESS;
  }
  RegCloseKey(key);
  return status == ERROR_SUCCESS;
}
}

void FlutterWindow::ConfigureTray(bool enable) {
  if (!enable) {
    if (hotkey_registered_) UnregisterHotKey(GetHandle(), kHotKey);
    if (tray_enabled_) Shell_NotifyIconW(NIM_DELETE, &tray_);
    hotkey_registered_ = false;
    tray_enabled_ = false;
    return;
  }
  if (!tray_enabled_) {
    tray_.cbSize = sizeof(tray_);
    tray_.hWnd = GetHandle();
    tray_.uID = 1;
    tray_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    tray_.uCallbackMessage = kTrayMessage;
    tray_.hIcon = LoadIconW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
    wcscpy_s(tray_.szTip, L"Verlium");
    tray_enabled_ = Shell_NotifyIconW(NIM_ADD, &tray_) != FALSE;
  }
  if (tray_enabled_ && !hotkey_registered_) {
    hotkey_registered_ =
        RegisterHotKey(GetHandle(), kHotKey, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'V') != FALSE;
  }
}

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  companion_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "verlium/companion",
      &flutter::StandardMethodCodec::GetInstance());
  companion_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "tray") {
      const bool enable = std::get<bool>(*call.arguments());
      ConfigureTray(enable);
      if (enable != tray_enabled_) { result->Error("tray", "Tray unavailable"); return; }
      result->Success(flutter::EncodableValue(hotkey_registered_));
      return;
    } else if (call.method_name() == "startup") {
      if (!SetStartup(std::get<bool>(*call.arguments()))) {
        result->Error("startup", "Could not update Windows startup"); return;
      }
    } else if (call.method_name() == "notify") {
      if (tray_enabled_) {
        const auto& text = std::get<std::string>(*call.arguments());
        tray_.uFlags = NIF_INFO;
        wcscpy_s(tray_.szInfoTitle, L"Verlium");
        int size = MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, nullptr, 0);
        if (size > 0) {
          std::wstring wide(size, L'\0');
          MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, wide.data(), size);
          wcsncpy_s(tray_.szInfo, wide.c_str(), _TRUNCATE);
          Shell_NotifyIconW(NIM_MODIFY, &tray_);
        }
      }
    } else { result->NotImplemented(); return; }
    result->Success();
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  ConfigureTray(false);
  companion_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  // Explorer drops notification icons on restart. Keep a hidden window recoverable.
  if (kTaskbarCreated && message == kTaskbarCreated && tray_enabled_) {
    tray_enabled_ = false;
    ConfigureTray(true);
    if (!tray_enabled_) {
      ConfigureTray(false);
      ShowWindow(hwnd, SW_RESTORE);
    }
    return 0;
  }

  switch (message) {
    case WM_CLOSE:
      if (tray_enabled_) { ShowWindow(hwnd, SW_HIDE); return 0; }
      break;
    case WM_HOTKEY:
      if (wparam == kHotKey && hotkey_registered_ && companion_) {
        ShowWindow(hwnd, SW_RESTORE);
        SetForegroundWindow(hwnd);
        companion_->InvokeMethod("capture", nullptr);
        return 0;
      }
      break;
    case kTrayMessage:
      if (lparam == WM_LBUTTONUP || lparam == NIN_BALLOONUSERCLICK) {
        ShowWindow(hwnd, SW_RESTORE);
        SetForegroundWindow(hwnd);
      } else if (lparam == WM_RBUTTONUP) {
        POINT pos{};
        GetCursorPos(&pos);
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, 1, L"Open Verlium");
        AppendMenuW(menu, MF_STRING, 2, L"Quick capture");
        AppendMenuW(menu, MF_STRING, 3, L"Quit");
        SetForegroundWindow(hwnd);
        const int selected = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pos.x, pos.y, 0, hwnd, nullptr);
        DestroyMenu(menu);
        if (selected == 3) { ConfigureTray(false); PostMessage(hwnd, WM_CLOSE, 0, 0); }
        if (selected == 1 || selected == 2) {
          ShowWindow(hwnd, SW_RESTORE);
          SetForegroundWindow(hwnd);
          if (selected == 2 && companion_) companion_->InvokeMethod("capture", nullptr);
        }
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
