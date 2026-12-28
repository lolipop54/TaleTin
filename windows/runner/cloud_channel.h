#pragma once
#include <windows.h>
#include <wincrypt.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <memory>
#include <vector>

inline void RegisterCloudVault(flutter::BinaryMessenger* messenger) {
  using flutter::EncodableValue;
  flutter::MethodChannel<EncodableValue> channel(
      messenger, "taletin/cloud", &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "seal" && call.method_name() != "unseal") {
      result->NotImplemented();
      return;
    }
    const auto* bytes = std::get_if<std::vector<uint8_t>>(call.arguments());
    if (!bytes || bytes->empty() || bytes->size() > MAXDWORD) {
      result->Error("vault", "Invalid account");
      return;
    }
    DATA_BLOB in{static_cast<DWORD>(bytes->size()), const_cast<BYTE*>(bytes->data())};
    DATA_BLOB out{};
    // Bind secrets to this Windows user, including in portable builds.
    const BOOL ok = call.method_name() == "seal"
        ? CryptProtectData(&in, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out)
        : CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out);
    if (!ok) {
      result->Error("vault", "Cannot open cloud account");
      return;
    }
    std::vector<uint8_t> data(out.pbData, out.pbData + out.cbData);
    SecureZeroMemory(out.pbData, out.cbData);
    LocalFree(out.pbData);
    result->Success(EncodableValue(data));
  });
}
