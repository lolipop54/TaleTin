# TaleTin 内置的 OpenList 组件

应用使用 [OpenList v4.2.10](https://github.com/OpenListTeam/OpenList/tree/v4.2.10) 的百度驱动和 WebDAV 实现。使用者在应用内选择百度网盘并完成授权即可。开发者只在首次构建、更新依赖或修改 Go 代码时需要重新生成组件。构建目录 `dist/` 不进 Git。

## 从 Windows 构建

使用 64 位 Go 1.26.4 或更高版本、带 gcc 的 LLVM-MinGW 和 Android NDK r28。先让当前终端能直接运行 go 和 gcc。从项目根目录执行以下命令。把 NDK 位置换成本机路径。

```powershell
pwsh -NoProfile -File tools/openlist/build.ps1 -Ndk "$env:LOCALAPPDATA/Android/Sdk/ndk/28.2.13676358"
```

单端可加 `-Platform windows` 或 `-Platform android`。生成的 `dist/taletin_openlist.dll` 面向 Windows x64，`dist/openlist.aar` 包含 arm64-v8a、armeabi-v7a、x86_64 三种 Android 库。Go 通过 c-shared 导出两个入口，分别负责处理命令和释放返回字符串。Android 由 Gradle 集成 AAR，Windows 由 CMake 安装 DLL 和许可证。按项目原有命令构建 Flutter。若只需 WebDAV，可以在 Flutter 构建命令中加 `--dart-define=GT_INCLUDE_OPENLIST=false`，无需生成这两个文件。

## 运行与验证

- 百度目录查询走原 WebDAV 处理，读取文件走同一挂载的 OpenList 对象查询、链接复用和 HTTP 代理。主动刷新目录或查询文件时重新核对，读取同一文件的分段无需反复遍历上级。不同文件的传输可重叠，驱动内可能更新授权的步骤仍互斥。临时链接仅保存在 OpenList 内存中。
- 开发测试包可指定 `--dart-define=GT_CLOUD_TIMING=true`。日志 `TTDrive` 各列依次为打开次数、请求开始和收到响应头时刻、请求类型（0 查文件、1 列目录、2 整体读取、3 分段）、等待处理位置和驱动锁的时间、查目录时间、获取下载链接时间、远端返回响应头时间、实际查目录次数、实际取链接次数。时间单位为毫秒，取链接包含百度 filemetas 和 HEAD。等待另一条请求生成同一个链接的时间可能落在未细分耗时里。切勿记录请求地址、文件名和授权。
- 显式打开计时后可用 `--dart-define=GT_CLOUD_TRIAL=serial` 对照原先整次请求互斥且目录不缓存的设置。其他非空值只隔离实验阅读缓存，正常构建无需指定。测试时保持用户数据和阅读位置不变，按同一页对照。

- 组件只在百度网盘连接期间启动。只读服务绑定 127.0.0.1，固定路径 /dav/，每次新建挂载随机生成凭证。服务端只配置一个账号的根目录，禁止 MOVE、PUT、DELETE 等操作和无限深度枚举。WebDAV 采用本机代理，客户端不持久化 CDN 链接。
- 百度授权和令牌刷新使用 [OpenList 授权服务](https://doc.oplist.org/ecosystem/official_APIpage)。实际可访问目录、授权时效、速度、分段下载能力仍取决于服务和网盘账号。勿在日志、工单、截图或测试文件中粘贴真实回调地址或账号令牌。
- 人工回归时分别登录普通百度账号和自建 WebDAV，打开多级中文目录、收藏、返回、重新登录。验证断网重试、同路径换新内容、取消下载后续传、账号间同名书、设备重启后书架重开、移除账号后本地副本离线可读。检查 Android 和 Windows 的授权页都在面板内，在线封面有云图标，本地封面无图标。

## 分发

OpenList 使用 GNU AGPL v3，许可证随组件打包，见 [LICENSE.OpenList.txt](LICENSE.OpenList.txt)。分发含该组件的版本前要核对整体程序的许可证兼容性、对应源代码及构建材料的提供方式，以及第三方授权服务的使用条件。请勿把真实用户凭据或测试书籍放入发布材料。
