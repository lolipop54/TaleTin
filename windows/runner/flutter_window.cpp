#include "flutter_window.h"

#include <commctrl.h>
#include <wtsapi32.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.UI.h>
#include <UserConsentVerifierInterop.h>
#include <flutter/standard_method_codec.h>
#include <optional>

#include "file_drop_target.h"
#include "cloud_channel.h"
#include "reader_window_trace.h"
#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr UINT kSavedClose = WM_APP + 153;
constexpr UINT kVerified = WM_APP + 155;

// 让 Windows Hello 绑定当前窗口。回调可能来自其他线程，结果交回窗口线程。
void VerifyDevice(HWND window) {
  using namespace winrt::Windows::Security::Credentials::UI;
  using Operation = winrt::Windows::Foundation::IAsyncOperation<UserConsentVerificationResult>;
  try {
    const auto interop = winrt::get_activation_factory<UserConsentVerifier,
                                                      IUserConsentVerifierInterop>();
    Operation task{nullptr};
    const winrt::hstring prompt{L"重设分组密码"};
    winrt::check_hresult(interop->RequestVerificationForWindowAsync(
        window, static_cast<HSTRING>(winrt::get_abi(prompt)),
        winrt::guid_of<Operation>(), winrt::put_abi(task)));
    task.Completed([window](const Operation& operation, auto status) {
      bool success = false;
      try {
        success = status == winrt::Windows::Foundation::AsyncStatus::Completed &&
                  operation.GetResults() == UserConsentVerificationResult::Verified;
      } catch (const winrt::hresult_error&) {}
      PostMessage(window, kVerified, success, 0);
    });
  } catch (const winrt::hresult_error&) {
    PostMessage(window, kVerified, FALSE, 0);
  }
}

bool IsValidLogicalSize(const int32_t* value) {
  return value != nullptr && *value > 0 && *value <= 32767;
}

flutter::EncodableValue EncodePlacement(
    const std::optional<Win32Window::Placement>& placement) {
  if (!placement) return flutter::EncodableValue();
  using flutter::EncodableValue;
  flutter::EncodableMap bounds;
  const auto write_size = [&bounds](const char* width, const char* height,
                                   const Win32Window::Size& size) {
    bounds.emplace(EncodableValue(width), EncodableValue(static_cast<int32_t>(size.width)));
    bounds.emplace(EncodableValue(height), EncodableValue(static_cast<int32_t>(size.height)));
  };
  write_size("width", "height", placement->normal);
  if (placement->maximized) {
    write_size("maximizedWidth", "maximizedHeight", *placement->maximized);
  }
  return EncodableValue(std::move(bounds));
}

LRESULT CALLBACK FilterMouseMove(HWND view, UINT message, WPARAM buttons,
                                 LPARAM position, UINT_PTR id, DWORD_PTR) {
  // Flutter captures this HWND on a client left-button down. After a title-bar
  // double click, resizing can move the client under the still-held button.
  // Forward that move as a hover, so it cannot start a tap without a matching up.
  if (message == WM_MOUSEMOVE && (buttons & MK_LBUTTON) && GetCapture() != view) {
    buttons &= ~static_cast<WPARAM>(MK_LBUTTON);
  } else if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(view, FilterMouseMove, id);
  }
  return DefSubclassProc(view, message, buttons, position);
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, BookActivation& activation)
    : project_(project), activation_(activation) {}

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
  if (!activation_.Attach(GetHandle(), flutter_controller_->engine()->messenger())) return false;
  associations_ = std::make_unique<FileAssociations>(
      GetHandle(), flutter_controller_->engine()->messenger());
  RegisterCloudVault(flutter_controller_->engine()->messenger());
  close_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "taletin/window_close",
      &flutter::StandardMethodCodec::GetInstance());
  close_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "ready") {
      close_ready_ = true;
    } else if (call.method_name() == "saved") {
      if (close_pending_) PostMessage(GetHandle(), kSavedClose, 0, 0);
    } else if (call.method_name() == "cancel") {
      close_pending_ = false;
    } else if (call.method_name() == "getPlacement") {
      result->Success(EncodePlacement(ReadPlacement()));
      return;
    } else if (call.method_name() == "restorePlacement") {
      const auto* args = std::get_if<flutter::EncodableList>(call.arguments());
      if (args == nullptr || args->size() != 3) {
        result->Error("invalidPlacement", "Expected width, height and maximized state");
        return;
      }
      const auto* width = std::get_if<int32_t>(&(*args)[0]);
      const auto* height = std::get_if<int32_t>(&(*args)[1]);
      const auto* maximized = std::get_if<bool>(&(*args)[2]);
      if (!IsValidLogicalSize(width) || !IsValidLogicalSize(height) || maximized == nullptr) {
        result->Error("invalidPlacement", "Invalid window size or state");
        return;
      }
      const Size size(static_cast<unsigned int>(*width),
                      static_cast<unsigned int>(*height));
      if (!RestorePlacement(size, *maximized)) {
        result->Error("resizeFailed", "Could not restore the Windows window size");
        return;
      }
    } else {
      result->NotImplemented();
      return;
    }
    result->Success();
  });
  private_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "taletin/private",
      &flutter::StandardMethodCodec::GetInstance());
  private_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "recover" && !verification_) {
      verification_ = std::move(result);
      VerifyDevice(GetHandle());
    } else {
      result->Success(flutter::EncodableValue(false));
    }
  });
  WTSRegisterSessionNotification(GetHandle(), NOTIFY_FOR_THIS_SESSION);
  listening_ = std::make_unique<WindowsListening>(
      GetHandle(), flutter_controller_->engine()->messenger());
  const HWND view = flutter_controller_->view()->GetNativeWindow();
  SetWindowSubclass(view, FilterMouseMove, 1, 0);
  SetChildContent(view);
  reader_window_trace_ = std::make_unique<ReaderWindowTrace>(
      GetHandle(), view, flutter_controller_->engine()->messenger());
  file_drop_target_ = FileDropTarget::Register(
      flutter_controller_->view()->GetNativeWindow(),
      flutter_controller_->engine()->messenger());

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
  activation_.Detach();
  associations_.reset();
  WTSUnRegisterSessionNotification(GetHandle());
  if (private_channel_) {
    private_channel_->SetMethodCallHandler(nullptr);
    private_channel_.reset();
    verification_.reset();
  }
  if (close_channel_) {
    close_channel_->SetMethodCallHandler(nullptr);
    close_channel_.reset();
  }
  listening_.reset();
  reader_window_trace_.reset();
  if (file_drop_target_) {
    file_drop_target_->Detach();
    file_drop_target_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == FileAssociations::kReady && associations_) {
    associations_->Complete();
    return 0;
  }
  if (message == BookActivation::kChanged) {
    if (!close_pending_) activation_.Notify();
    return 0;
  }
  if (message == kVerified && verification_) {
    auto result = std::move(verification_);
    result->Success(flutter::EncodableValue(wparam != 0));
    return 0;
  }
  if (private_channel_ && ((message == WM_WTSSESSION_CHANGE && wparam == WTS_SESSION_LOCK) ||
                           (message == WM_SIZE && wparam == SIZE_MINIMIZED))) {
    private_channel_->InvokeMethod("lock", nullptr);
  }
  // MediaPlayer creates other top-level HWNDs. Flutter's last-window check
  // may consequently omit the exit request for our actual reader window.
  if (message == WM_CLOSE && close_ready_) {
    if (!close_pending_) {
      close_pending_ = true;
      activation_.StopReceiving();
      close_channel_->InvokeMethod("save", std::make_unique<flutter::EncodableValue>(
                                              EncodePlacement(ReadPlacement())));
    }
    return 0;
  }
  if (message == kSavedClose && close_pending_) {
    listening_->FinishClose();
    return 0;
  }
  if (message == WindowsListening::kClosed && close_pending_) {
    DestroyWindow(hwnd);
    PostQuitMessage(0);
    return 0;
  }
  if (listening_ && message == WindowsListening::kDispatch) {
    listening_->Dispatch();
    return 0;
  }
  if (listening_ && message == WM_POWERBROADCAST && wparam == PBT_APMSUSPEND) {
    listening_->Suspend();
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
