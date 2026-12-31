#include "book_activation.h"

#include <filesystem>
#include <functional>

#include "book_activation_access.h"
#include "utils.h"

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
namespace fs = std::filesystem;
using book_activation::Access;
constexpr DWORD kLimit = book_activation::kMaxRequest;

// 与 windows_app_storage.dart 一致。按书库目录区分，不能按程序版本或窗口标题区分。
std::wstring LibraryKey() {
  wchar_t path[32768]{};
  GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
  fs::path root = fs::path(path).parent_path();
#ifdef GT_ISOLATED_LIBRARY
  root /= L"TaleTin-test-library";
#else
  if (GetFileAttributesW((root / L"TaleTin.portable").c_str()) != INVALID_FILE_ATTRIBUTES) {
    root /= L"TaleTin-data";
  } else {
    GetEnvironmentVariableW(L"LOCALAPPDATA", path, ARRAYSIZE(path));
    root = fs::path(path) / L"TaleTin";
  }
#endif
  std::error_code error;
  const auto resolved = fs::weakly_canonical(root, error);
  auto name = (error ? root : resolved).wstring();
  CharLowerBuffW(name.data(), static_cast<DWORD>(name.size()));
  return L"TaleTin.Library." + std::to_wstring(std::hash<std::wstring>{}(name));
}

std::wstring PipeName(const std::wstring& key) {
  DWORD session = 0;
  ProcessIdToSessionId(GetCurrentProcessId(), &session);
  return L"\\\\.\\pipe\\" + key + L"." + std::to_wstring(session);
}

// 每次只挂起一个读写。关窗时取消等待，避免退出后遗留无窗口进程。
bool Finish(HANDLE pipe, OVERLAPPED& io, BOOL done, DWORD& bytes,
            HANDLE stop, DWORD timeout) {
  if (!done) {
    if (GetLastError() != ERROR_IO_PENDING) return false;
    const HANDLE events[] = {io.hEvent, stop};
    if (WaitForMultipleObjects(stop ? 2 : 1, events, FALSE, timeout) != WAIT_OBJECT_0) {
      CancelIoEx(pipe, &io);
      GetOverlappedResult(pipe, &io, &bytes, TRUE);
      return false;
    }
  }
  return GetOverlappedResult(pipe, &io, &bytes, FALSE) != FALSE;
}

bool Forward(HANDLE pipe, const std::string& payload) {
  ULONG owner = 0;
  if (GetNamedPipeServerProcessId(pipe, &owner)) AllowSetForegroundWindow(owner);
  OVERLAPPED io{};
  io.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!io.hEvent) return false;
  DWORD size = static_cast<DWORD>(payload.size());
  DWORD bytes = 0;
  char ack = 0;
  const BOOL sent = WriteFile(pipe, payload.data(), size, nullptr, &io);
  bool ok = Finish(pipe, io, sent, bytes, nullptr, 3000) && bytes == size;
  if (ok) {
    const BOOL read = ReadFile(pipe, &ack, 1, nullptr, &io);
    ok = Finish(pipe, io, read, bytes, nullptr, 3000) && bytes == 1 && ack == 1;
  }
  CloseHandle(io.hEvent);
  return ok;
}
}  // namespace

BookActivation::~BookActivation() {
  StopReceiving();
  if (lock_) {
    ReleaseMutex(lock_);
    CloseHandle(lock_);
  }
}

BookActivation::Start BookActivation::Begin(const std::vector<std::string>& args) {
  key_ = LibraryKey();
  // 在发起进程中解析相对路径，已有窗口的工作目录可能不同。
  std::string payload;
  for (const auto& arg : args) {
    if (arg.empty() || arg.front() == '-') continue;
    std::error_code error;
    auto path = fs::absolute(fs::u8path(arg), error);
    if (error) continue;
    payload += Utf8FromUtf16(path.c_str());
    payload.push_back('\0');
  }
  // 打开已存在的互斥量时不请求完全控制。传入空路径表示只唤起窗口。
  if (payload.empty()) payload.push_back('\0');
  HANDLE mutex = CreateMutexExW(nullptr, (L"Local\\" + key_).c_str(), 0,
                                SYNCHRONIZE | MUTEX_MODIFY_STATE);
  if (!mutex && GetLastError() != ERROR_ACCESS_DENIED) return Start::failed;
  const auto name = PipeName(key_);
  const auto deadline = GetTickCount64() + 15000;
  // 两次双击可能在第一个窗口创建前到达，或恰好赶上正在保存并退出。
  while (GetTickCount64() < deadline) {
    const auto state = mutex ? WaitForSingleObject(mutex, 0) : WAIT_TIMEOUT;
    if (state == WAIT_OBJECT_0 || state == WAIT_ABANDONED) {
      lock_ = mutex;
      Queue(payload);
      return Start::primary;
    }
    if (state != WAIT_TIMEOUT) break;
    HANDLE client = CreateFileW(name.c_str(), book_activation::kClientAccess, 0,
                                nullptr, OPEN_EXISTING, FILE_FLAG_OVERLAPPED |
                                SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, nullptr);
    if (client != INVALID_HANDLE_VALUE) {
      const bool accepted = Forward(client, payload);
      CloseHandle(client);
      if (accepted) {
        if (mutex) CloseHandle(mutex);
        return Start::forwarded;
      }
    }
    Sleep(40);
  }
  if (mutex) CloseHandle(mutex);
  return Start::failed;
}

void BookActivation::Queue(const std::string& payload) {
  for (size_t pos = 0; pos < payload.size();) {
    auto end = payload.find('\0', pos);
    if (end == std::string::npos) break;
    auto path = payload.substr(pos, end - pos);
    if (!path.empty() && (files_.empty() || files_.back() != path)) {
      files_.push_back(std::move(path));
    }
    pos = end + 1;
  }
}

void BookActivation::Listen(HWND window) {
  OVERLAPPED io{};
  io.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!io.hEvent) return;
  std::string buffer(kLimit, '\0');
  while (WaitForSingleObject(stop_, 0) == WAIT_TIMEOUT) {
    DWORD bytes = 0;
    const BOOL connected = ConnectNamedPipe(pipe_, &io);
    if (!connected && GetLastError() != ERROR_PIPE_CONNECTED &&
        !Finish(pipe_, io, connected, bytes, stop_, INFINITE)) {
      DisconnectNamedPipe(pipe_);
      continue;
    }
    const BOOL read = ReadFile(pipe_, buffer.data(), kLimit, nullptr, &io);
    if (Finish(pipe_, io, read, bytes, stop_, 3000) && bytes > 0 &&
        buffer[bytes - 1] == '\0' && WaitForSingleObject(stop_, 0) == WAIT_TIMEOUT) {
      const auto access = book_activation::CheckSender(pipe_);
      bool accepted = false;
      if (access != Access::reject) {
        std::lock_guard<std::mutex> guard(pending_lock_);
        // 用户可能还在确认上一条请求。限制未处理的请求数量，避免排队耗尽内存。
        if (pending_.size() < 32) {
          pending_.push_back({std::string(buffer.data(), bytes), access == Access::confirm});
          accepted = PostMessageW(window, kChanged, 0, 0) != FALSE;
          if (!accepted) pending_.pop_back();
        }
      }
      // 只确认已接收请求。选择是否打开文件由主窗口完成，发送进程无需等待用户操作。
      char ack = accepted ? 1 : 0;
      const BOOL sent = WriteFile(pipe_, &ack, 1, nullptr, &io);
      if (Finish(pipe_, io, sent, bytes, stop_, 3000)) {
        // 等对端读完确认后关闭，立即断开会丢弃未读的确认字节。
        const BOOL end = ReadFile(pipe_, &ack, 1, nullptr, &io);
        Finish(pipe_, io, end, bytes, stop_, 3000);
      }
    }
    DisconnectNamedPipe(pipe_);
  }
  CloseHandle(io.hEvent);
}

void BookActivation::StopReceiving() {
  if (stop_) SetEvent(stop_);
  if (listener_.joinable()) listener_.join();
  if (pipe_ != INVALID_HANDLE_VALUE) CloseHandle(pipe_);
  if (stop_) CloseHandle(stop_);
  pipe_ = INVALID_HANDLE_VALUE;
  stop_ = nullptr;
}

void BookActivation::Notify() {
  // MessageBox 会继续分发消息。不要嵌套弹窗，也不要在等待用户时占用接收锁。
  if (!window_ || notifying_) return;
  notifying_ = true;
  if (IsIconic(window_)) ShowWindow(window_, SW_RESTORE);
  SetForegroundWindow(window_);
  while (window_ && stop_) {
    Request request;
    {
      std::lock_guard<std::mutex> guard(pending_lock_);
      if (pending_.empty()) break;
      request = std::move(pending_.front());
      pending_.pop_front();
    }
    if (request.needs_confirmation) {
      if (request.payload.size() == 1) continue;  // 只唤起，无文件。
      const bool approved = book_activation::ConfirmRequest(request.payload, [this](const auto& path) {
        const auto question = L"来自较低权限的打开请求。是否在当前窗口打开此文件？\n\n" + path;
        return MessageBoxW(window_, question.c_str(), L"TaleTin",
                           MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) == IDYES;
      });
      if (!approved || !window_ || !stop_) continue;
    }
    Queue(request.payload);
  }
  notifying_ = false;
  if (window_ && stop_ && !files_.empty()) channel_->InvokeMethod("changed", nullptr);
}

bool BookActivation::Attach(HWND window, flutter::BinaryMessenger* messenger) {
  window_ = window;
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "gtreader/external_book_open", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "next") {
      if (files_.empty()) return result->Success();
      result->Success(EncodableValue(EncodableMap{
          {EncodableValue("id"), EncodableValue(next_id_)},
          {EncodableValue("path"), EncodableValue(files_.front())}}));
    } else if (call.method_name() == "complete") {
      const auto* args = std::get_if<EncodableMap>(call.arguments());
      if (!args || !args->count(EncodableValue("id")) || files_.empty() ||
          args->at(EncodableValue("id")).LongValue() != next_id_) {
        return result->Success(EncodableValue(false));
      }
      files_.pop_front();
      ++next_id_;
      result->Success(EncodableValue(files_.empty()));
    } else {
      result->NotImplemented();
    }
  });
  stop_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  pipe_ = book_activation::CreateInbox(PipeName(key_));
  if (!stop_ || pipe_ == INVALID_HANDLE_VALUE) return false;
  listener_ = std::thread(&BookActivation::Listen, this, window_);
  return true;
}

void BookActivation::Detach() {
  StopReceiving();
  window_ = nullptr;
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
}
