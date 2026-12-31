#include "book_activation_access.h"

#include <sddl.h>

namespace book_activation {
namespace {
struct Identity {
  std::wstring user;
  DWORD session = 0;
  DWORD integrity = 0;
};

bool ReadIdentity(HANDLE token, Identity& id) {
  DWORD size = 0;
  if (!GetTokenInformation(token, TokenSessionId, &id.session, sizeof(id.session), &size))
    return false;
  alignas(TOKEN_USER) BYTE data[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE]{};
  if (!GetTokenInformation(token, TokenUser, data, sizeof(data), &size)) return false;
  LPWSTR user = nullptr;
  if (!ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER*>(data)->User.Sid, &user))
    return false;
  id.user = user;
  LocalFree(user);
  if (!GetTokenInformation(token, TokenIntegrityLevel, data, sizeof(data), &size))
    return false;
  PSID sid = reinterpret_cast<TOKEN_MANDATORY_LABEL*>(data)->Label.Sid;
  id.integrity = *GetSidSubAuthority(sid, *GetSidSubAuthorityCount(sid) - 1);
  return true;
}

const Identity& Receiver() {
  static const Identity receiver = [] {
    Identity id;
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return id;
    const bool ok = ReadIdentity(token, id);
    CloseHandle(token);
    return ok ? id : Identity{};
  }();
  return receiver;
}
}  // namespace

HANDLE CreateInbox(const std::wstring& name) {
  const auto& receiver = Receiver();
  if (receiver.user.empty()) return INVALID_HANDLE_VALUE;
  // 只有开书请求的收件管道允许低完整性进程访问。只给本账户读写消息、读属性与等待权，
  // 不授予 GENERIC_WRITE（还包含创建新管道实例的权限），书库和互斥量权限不变。
  const auto sddl = L"D:P(A;;0x100083;;;" + receiver.user + L")S:(ML;;NW;;;LW)";
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) return INVALID_HANDLE_VALUE;
  SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor, FALSE};
  HANDLE pipe = CreateNamedPipeW(name.c_str(),
      PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE | FILE_FLAG_OVERLAPPED,
      PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
      1, 64, kMaxRequest, 3000, &attributes);
  LocalFree(descriptor);
  return pipe;
}

Access CheckSender(HANDLE pipe) {
  const auto& receiver = Receiver();
  // 不信任命令行或对方自报的权限。只获取最后一条消息的身份令牌，恢复自身身份后
  // 才读令牌、处理消息。此处不以请求者身份接触文件或执行任何应用操作。
  if (!ImpersonateNamedPipeClient(pipe)) return Access::reject;
  HANDLE token = nullptr;
  const BOOL opened = OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, TRUE, &token);
  if (!RevertToSelf()) RaiseFailFastException(nullptr, nullptr, 0);
  if (!opened) return Access::reject;
  Identity sender;
  const bool known = ReadIdentity(token, sender);
  CloseHandle(token);
  if (!known || sender.user != receiver.user || sender.session != receiver.session)
    return Access::reject;
  return sender.integrity < receiver.integrity ? Access::confirm : Access::direct;
}

bool ConfirmRequest(const std::string& payload,
                    const std::function<bool(const std::wstring&)>& ask) {
  // 跨权限时每次只接受一个明确的路径，不能展示一本书却把其余路径一起入队。
  // 这里只解析文字，用户确认前不检查文件是否存在，也不读取网络共享。
  if (payload.size() < 2 || payload.size() > kMaxRequest ||
      payload.find('\0') != payload.size() - 1) return false;
  int bytes = static_cast<int>(payload.size() - 1);
  int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                   payload.data(), bytes, nullptr, 0);
  if (length <= 0) return false;
  std::wstring display(length, L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, payload.data(), bytes,
                           display.data(), length)) return false;
  for (wchar_t c : display) {
    if (c < 32 || (c >= 0x2028 && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069))
      return false;
  }
  bool drive = display.size() >= 3 && display[1] == L':' && display[2] == L'\\';
  bool unc = display.rfind(L"\\\\", 0) == 0;
  return (drive || unc) && ask(display);
}
}  // namespace book_activation
