#include "file_associations.h"

#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <filesystem>

#include "utils.h"

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
using std::wstring;
constexpr auto kApps = L"Software\\RegisteredApplications";
constexpr auto kApp = L"TaleTinPortable";
constexpr auto kRoot = L"Software\\TaleTinPortable";
constexpr auto kCaps = L"Software\\TaleTinPortable\\Capabilities";
constexpr auto kClasses = L"Software\\Classes\\";
constexpr const wchar_t* kFormats[] = {L"epub", L"txt", L"mobi", L"azw3",
                                      L"pdf", L"cbz", L"zip"};

wstring Executable() {
  wchar_t path[32768]{};
  GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
  return path;
}

bool Portable(const wstring& exe) {
#ifdef GT_ISOLATED_LIBRARY
  return false;
#else
  const auto marker = std::filesystem::path(exe).parent_path() / L"TaleTin.portable";
  return GetFileAttributesW(marker.c_str()) != INVALID_FILE_ATTRIBUTES;
#endif
}

bool Write(const wstring& key, const wchar_t* name, const wstring& text) {
  return RegSetKeyValueW(HKEY_CURRENT_USER, key.c_str(), name, REG_SZ, text.c_str(),
                         static_cast<DWORD>((text.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}

bool OwnsRegistration(const wstring& exe) {
  wchar_t path[32768]{};
  DWORD size = sizeof(path);
  return RegGetValueW(HKEY_CURRENT_USER, kRoot, L"Executable", RRF_RT_REG_SZ,
                      nullptr, path, &size) == ERROR_SUCCESS && !_wcsicmp(path, exe.c_str());
}

// 便携版只写当前用户，独立于安装版。移动目录后重新登记会更新所有打开命令。
bool RegisterPortable(const wstring& exe) {
  const auto icon = L"\"" + exe + L"\",0";
  const auto command = L"\"" + exe + L"\" \"%1\"";
  const wstring label = L"TaleTin 便携版";
  if (!Write(kCaps, L"ApplicationName", label) ||
      !Write(kCaps, L"ApplicationDescription", L"TaleTin 电子书阅读器") ||
      !Write(kCaps, L"ApplicationIcon", icon)) return false;
  for (const auto* format : kFormats) {
    const auto ext = wstring(L".") + format;
    const auto id = kApp + ext;
    const auto key = kClasses + id;
    const auto candidates = kClasses + ext + L"\\OpenWithProgids";
    if (!Write(key, nullptr, label + L" " + format) ||
        !Write(key + L"\\Application", L"ApplicationName", label) ||
        !Write(key + L"\\Application", L"ApplicationIcon", icon) ||
        !Write(key + L"\\DefaultIcon", nullptr, icon) ||
        !Write(key + L"\\shell\\open\\command", nullptr, command) ||
        !Write(wstring(kCaps) + L"\\FileAssociations", ext.c_str(), id) ||
        !Write(candidates, id.c_str(), L"")) return false;
  }
  return Write(kApps, kApp, kCaps) && Write(kRoot, L"Executable", exe);
}

bool Removed(LSTATUS status) {
  return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND ||
         status == ERROR_PATH_NOT_FOUND;
}

bool UnregisterPortable(const wstring& exe) {
  // 另一目录的便携版已接管登记时，不清除它的路径。
  if (!OwnsRegistration(exe)) return false;
  for (const auto* format : kFormats) {
    const auto ext = wstring(L".") + format;
    const auto id = kApp + ext;
    const auto candidates = kClasses + ext + L"\\OpenWithProgids";
    if (!Removed(RegDeleteKeyValueW(HKEY_CURRENT_USER, candidates.c_str(), id.c_str())) ||
        !Removed(RegDeleteTreeW(HKEY_CURRENT_USER, (kClasses + id).c_str()))) return false;
  }
  return Removed(RegDeleteKeyValueW(HKEY_CURRENT_USER, kApps, kApp)) &&
         Removed(RegDeleteTreeW(HKEY_CURRENT_USER, kRoot));
}

EncodableMap Query(const wstring& exe, bool portable) {
  EncodableMap state;
  state[EncodableValue("portable")] = EncodableValue(portable);
  state[EncodableValue("registered")] = EncodableValue(portable && OwnsRegistration(exe));
  // 查询系统实际生效的打开程序，手动浏览 exe 建立的关联也算。不能按应用名猜测。
  for (const auto* format : kFormats) {
    wchar_t path[32768]{};
    DWORD count = ARRAYSIZE(path);
    const auto ext = wstring(L".") + format;
    const auto hr = AssocQueryStringW(ASSOCF_NOTRUNCATE, ASSOCSTR_EXECUTABLE,
                                      ext.c_str(), L"open", path, &count);
    state[EncodableValue(Utf8FromUtf16(format))] =
        EncodableValue(hr == S_OK && !_wcsicmp(path, exe.c_str()));
  }
  return state;
}

bool OpenSettings(HWND window) {
  const auto exe = Executable();
  const auto uri = Portable(exe)
      ? L"ms-settings:defaultapps?registeredAppUser=TaleTinPortable"
      : L"ms-settings:defaultapps?registeredAppMachine=TaleTin";
  auto launch = [window](const wchar_t* target) {
    return reinterpret_cast<INT_PTR>(ShellExecuteW(window, L"open", target, nullptr,
                                                    nullptr, SW_SHOWNORMAL)) > 32;
  };
  return launch(uri) || launch(L"ms-settings:defaultapps");
}
}  // namespace

FileAssociations::FileAssociations(HWND window, flutter::BinaryMessenger* messenger)
    : channel_(messenger, "taletin/file_associations", &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this, window](const auto& call, auto result) {
    const auto method = call.method_name();
    if (method == "settings") {
      if (OpenSettings(window)) return result->Success();
      return result->Error("settings", "无法打开 Windows 默认应用设置");
    }
    if (method != "query" && method != "register" && method != "unregister")
      return result->NotImplemented();
    if (pending_) return result->Error("busy", "正在读取打开方式");
    pending_ = std::move(result);
    // Shell 可能需要查询其他软件的关联，放到后台线程，结果回到窗口线程提交。
    worker_ = std::thread([this, window, method] {
      const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
      const auto exe = Executable();
      const bool portable = Portable(exe);
      success_ = method == "query" ||
          (portable && (method == "register" ? RegisterPortable(exe) : UnregisterPortable(exe)));
      if (method != "query") SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
      if (success_) state_ = Query(exe, portable);
      if (SUCCEEDED(com)) CoUninitialize();
      PostMessageW(window, kReady, 0, 0);
    });
  });
}

void FileAssociations::Complete() {
  if (!pending_) return;
  worker_.join();
  auto result = std::move(pending_);
  if (success_) result->Success(EncodableValue(std::move(state_)));
  else result->Error("registration", "无法更新当前用户的打开方式");
}

FileAssociations::~FileAssociations() {
  channel_.SetMethodCallHandler(nullptr);
  if (worker_.joinable()) worker_.join();
}
