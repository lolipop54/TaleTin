#include <windows.h>
#include <restartmanager.h>
#include <tlhelp32.h>
#include <cwchar>

// 只做只读查询。即使管理员也可能打不开正在退出的进程，不能把拒绝访问当成退出。
static bool OnlyExitedReaders(const wchar_t* file) {
  const DWORD attributes = GetFileAttributesW(file);
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) return false;
  const auto ext = wcsrchr(file, L'.');
  if (!ext || (_wcsicmp(ext, L".exe") && _wcsicmp(ext, L".dll"))) return false;

  WCHAR key[CCH_RM_SESSION_KEY + 1]{};
  DWORD session = 0;
  if (RmStartSession(&session, 0, key) != ERROR_SUCCESS) return false;
  RM_PROCESS_INFO owners[16]{};
  UINT needed = 0, count = ARRAYSIZE(owners);
  DWORD reason = 0;
  DWORD status = RmRegisterResources(session, 1, &file, 0, nullptr, 0, nullptr);
  if (status == ERROR_SUCCESS)
    status = RmGetList(session, &needed, &count, owners, &reason);
  RmEndSession(session);
  if (status != ERROR_SUCCESS || count == 0 || reason != 0) return false;

  // Windows 可能仍保留已退出进程的映像映射。仅当每个占用者都仍可在进程快照中
  // 确认为零线程的 taletin.exe 时允许改名。活进程、未知占用和查不到的 PID 一律拒绝。
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return false;
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  UINT verified = 0;
  if (Process32FirstW(snapshot, &entry)) {
    do {
      if (entry.cntThreads != 0 || _wcsicmp(entry.szExeFile, L"taletin.exe")) continue;
      for (UINT i = 0; i < count; ++i) {
        if (owners[i].Process.dwProcessId == entry.th32ProcessID) ++verified;
      }
    } while (Process32NextW(snapshot, &entry));
  }
  CloseHandle(snapshot);
  return verified == count;
}

int wmain(int argc, wchar_t** argv) {
  // 安装器只接受明确的确认码，启动失败、异常退出和常见的 0/1 退出码都不放行。
  return argc == 2 && OnlyExitedReaders(argv[1]) ? 7341 : 0;
}
