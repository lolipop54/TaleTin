#pragma once

#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// 每个书库只允许一个界面进程。后台分页进程不创建此对象。
class BookActivation {
 public:
  enum class Start { primary, forwarded, failed };
  ~BookActivation();
  Start Begin(const std::vector<std::string>& args);
  bool Attach(HWND window, flutter::BinaryMessenger* messenger);
  void Detach();
  void StopReceiving();
  void Notify();
  static constexpr UINT kChanged = WM_APP + 170;

 private:
  void Queue(const std::string& path);
  void Listen(HWND window);
  HANDLE pipe_ = INVALID_HANDLE_VALUE;
  HANDLE stop_ = nullptr;
  std::thread listener_;
  std::mutex pending_lock_;
  struct Request {
    std::string payload;
    bool needs_confirmation;
  };
  std::deque<Request> pending_;
  bool notifying_ = false;
  HANDLE lock_ = nullptr;
  HWND window_ = nullptr;
  std::wstring key_;
  std::deque<std::string> files_;
  int64_t next_id_ = 1;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};
