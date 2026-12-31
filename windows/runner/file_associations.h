#pragma once

#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <thread>

class FileAssociations {
 public:
  FileAssociations(HWND window, flutter::BinaryMessenger* messenger);
  ~FileAssociations();
  void Complete();
  static constexpr UINT kReady = WM_APP + 171;

 private:
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  std::thread worker_;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> pending_;
  flutter::EncodableMap state_;
  bool success_ = false;
};
