#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include <algorithm>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

RECT FitToWorkArea(HMONITOR monitor, POINT origin,
                   const Win32Window::Size& size, UINT dpi) {
  LONG width = MulDiv(size.width, dpi, USER_DEFAULT_SCREEN_DPI);
  LONG height = MulDiv(size.height, dpi, USER_DEFAULT_SCREEN_DPI);
  MONITORINFO info{sizeof(info)};
  if (GetMonitorInfo(monitor, &info)) {
    const RECT& work = info.rcWork;
    width = std::min(width, work.right - work.left);
    height = std::min(height, work.bottom - work.top);
    origin.x = std::clamp(origin.x, work.left, work.right - width);
    origin.y = std::clamp(origin.y, work.top, work.bottom - height);
  }
  return {origin.x, origin.y, origin.x + width, origin.y + height};
}

Win32Window::Size LogicalSize(const RECT& rect, UINT dpi) {
  return {static_cast<unsigned int>(MulDiv(rect.right - rect.left,
                                           USER_DEFAULT_SCREEN_DPI, dpi)),
          static_cast<unsigned int>(MulDiv(rect.bottom - rect.top,
                                           USER_DEFAULT_SCREEN_DPI, dpi))};
}

HRESULT SetWindowCloaked(HWND window, BOOL cloaked) {
  return DwmSetWindowAttribute(window, DWMWA_CLOAK, &cloaked, sizeof(cloaked));
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;
  const RECT bounds = FitToWorkArea(
      monitor, {Scale(origin.x, scale_factor), Scale(origin.y, scale_factor)},
      size, dpi);

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW, bounds.left, bounds.top,
      bounds.right - bounds.left, bounds.bottom - bounds.top,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  if (startup_cloaked_) {
    startup_cloaked_ = false;
    return SUCCEEDED(SetWindowCloaked(window_handle_, FALSE));
  }
  return ShowWindow(window_handle_, show_maximized_ ? SW_SHOWMAXIMIZED
                                                   : SW_SHOWNORMAL);
}

bool Win32Window::RestorePlacement(const Size& size, bool maximized) {
  // A startup retry can run after the error page is already visible.
  if (IsWindowVisible(window_handle_)) return true;

  RECT current;
  if (!GetWindowRect(window_handle_, &current)) return false;
  const HMONITOR monitor =
      MonitorFromWindow(window_handle_, MONITOR_DEFAULTTONEAREST);
  const UINT dpi = GetDpiForWindow(window_handle_);
  if (dpi == 0) return false;
  const RECT bounds = FitToWorkArea(monitor, {current.left, current.top}, size, dpi);
  if (!SetWindowPos(window_handle_, nullptr, bounds.left, bounds.top,
                    bounds.right - bounds.left, bounds.bottom - bounds.top,
                    SWP_NOZORDER | SWP_NOACTIVATE)) {
    return false;
  }

  const Size actual = LogicalSize(bounds, dpi);
  if (actual.width < size.width || actual.height < size.height) {
    // An automatic fit on a smaller screen should not replace the saved size.
    clamped_startup_size_ = ClampedStartupSize{size, actual};
  }

  show_maximized_ = maximized;
  if (maximized && SUCCEEDED(SetWindowCloaked(window_handle_, TRUE))) {
    // Let Windows lay out the maximized client area behind the compositor's
    // cloak, then reveal it only after Flutter draws that first frame.
    startup_cloaked_ = true;
    ShowWindow(window_handle_, SW_SHOWMAXIMIZED);
    if (!IsZoomed(window_handle_)) ShowWindow(window_handle_, SW_SHOWMAXIMIZED);
  }
  return true;
}

std::optional<Win32Window::Placement> Win32Window::ReadPlacement() const {
  const UINT dpi = GetDpiForWindow(window_handle_);
  WINDOWPLACEMENT placement{sizeof(placement)};
  if (dpi == 0 || !GetWindowPlacement(window_handle_, &placement)) {
    return std::nullopt;
  }
  RECT normal = placement.rcNormalPosition;
  if (placement.showCmd == SW_SHOWNORMAL && !GetWindowRect(window_handle_, &normal)) {
    return std::nullopt;
  }
  Size size = LogicalSize(normal, dpi);
  if (clamped_startup_size_ &&
      size.width == clamped_startup_size_->actual.width &&
      size.height == clamped_startup_size_->actual.height) {
    size = clamped_startup_size_->preferred;
  }
  return Placement{size, last_maximized_size_};
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      if (wparam == SIZE_MAXIMIZED) {
        RECT bounds;
        const UINT dpi = GetDpiForWindow(hwnd);
        if (dpi != 0 && GetWindowRect(hwnd, &bounds)) {
          last_maximized_size_ = LogicalSize(bounds, dpi);
        }
      } else if (wparam == SIZE_RESTORED) {
        last_maximized_size_.reset();
      }
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
