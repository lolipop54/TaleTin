#pragma once

#include <windows.h>
#include <functional>
#include <string>

namespace book_activation {
constexpr DWORD kMaxRequest = 256 * 1024;
constexpr DWORD kClientAccess = FILE_READ_DATA | FILE_WRITE_DATA | SYNCHRONIZE;
enum class Access { reject, confirm, direct };

HANDLE CreateInbox(const std::wstring& name);
// 只在成功读完一条消息后调用，使用 Windows 对本次写入者的身份记录。
Access CheckSender(HANDLE pipe);
bool ConfirmRequest(const std::string& payload,
                    const std::function<bool(const std::wstring&)>& ask);
}  // namespace book_activation
