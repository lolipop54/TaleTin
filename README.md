<h1 align="center">TaleTin</h1>
<p align="center">
  <img src="assets/pics/myic_launcher_dark.png#gh-dark-mode-only" width="240" alt="TaleTin">
  <img src="assets/pics/myic_launcher.png#gh-light-mode-only" width="240" alt="TaleTin">
</p>

<p align="center">把故事装进口袋，把时间留给阅读。</p>

<p align="center">
  <strong>Android · Windows · TXT / EPUB / MOBI / AZW3 / PDF / CBZ / ZIP</strong>
</p>

<p align="center">
  <a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-blue?style=plastic" alt="Flutter"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPLv3-blue?style=plastic" alt="License: GPL-3.0-only"></a>
  <img src="https://img.shields.io/badge/Platform-Android%20%7C%20Windows-lightgrey?style=plastic" alt="支持 Android 和 Windows">
</p>

<p align="center">
  <a href="https://github.com/lolipop54/TaleTin/releases"><strong>下载安装包</strong></a> ·
  <a href="#开始阅读">版本选择与导入</a> ·
  <a href="https://github.com/lolipop54/TaleTin/releases">更新日志</a>
</p>

<p align="center">
  <a href="#自研排版">自研排版</a> ·
  <a href="#漫画和图片集">漫画和图片集</a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#翻页帧率对比">翻页帧率对比</a> ·
  <a href="#翻页动画">翻页动画</a> ·
  <a href="#检查更新">检查更新</a> ·
  <a href="#从源码构建">从源码构建</a> ·
  <a href="#开源协议">开源协议</a>
</p>

TaleTin 是一款用 Flutter 开发的本地阅读器。你可以在 Android 和 Windows 上读小说、看漫画、翻阅 PDF。

## 自研排版

TXT 和 EPUB、MOBI、AZW3 支持横排和竖排。

<p align="center">
  <a href="readme/竖排阅读.png"><img src="readme/竖排阅读.png" width="840" alt="双页竖排阅读，日文正文旁显示假名注音"></a>
</p>

排版引擎为自研的dart+rust自排版，会尽量保留书中的标题样式、配色、图文布局、表格、数学公式、注音和脚注。选择「原书字体」还能使用书中内嵌的字体。

<table>
  <tr>
    <th align="center">标题与配色</th>
    <th align="center">数学公式</th>
    <th align="center">分栏图文</th>
  </tr>
  <tr>
    <td align="center">
      <img src="readme/自研排版-01.jpg" width="240" alt="带边框的章节标题与蓝色正文">
    </td>
    <td align="center">
      <img src="readme/自研排版-02.jpg" width="240" alt="正文中的分式、下标和数学符号">
    </td>
    <td align="center">
      <img src="readme/自研排版-03.jpg" width="240" alt="分两栏排列的图解烹饪步骤">
    </td>
  </tr>
</table>

## 漫画和图片集

导入 CBZ 或装有图片的 ZIP，无需解压。可以单页或双页阅读，选择从左往右或从右往左翻页，也可以连续滚动看长条漫画。

如果一张图片里并排放着两页，在漫画设置中打开「拆分双页」，就能按翻页方向逐页看。这个选项默认关闭，设置按书籍保存。

- **自动**　识别跨页图，跳过封面、竖图和方图。
- **所有横图**　拆分每一张横图，包括横向封面。
- **滚动时也拆分**　选好拆分方式后，打开这个开关，连续滚动时也能依次阅读左右两页。

<p align="center">
  <a href="readme/漫画阅读.png"><img src="readme/漫画阅读.png" width="840" alt="横屏双页阅读黑白漫画"></a>
</p>

## 界面预览

### Android 端

<table>
  <tr>
    <th align="center">书架与分组</th>
    <th align="center">阅读统计</th>
    <th align="center">设置</th>
  </tr>
  <tr>
    <td align="center"><img src="readme/书架分类.jpg" width="240" alt="书架上的分组标签、隐私分组和编辑按钮"></td>
    <td align="center"><img src="readme/阅读记录.jpg" width="240" alt="阅读时长概览、阅读日历和趋势"></td>
    <td align="center"><img src="readme/设置页.jpg" width="240" alt="外观、阅读和数据设置"></td>
  </tr>
  <tr>
    <th align="center">智能导入</th>
    <th align="center">正文排版</th>
    <th align="center">表格显示</th>
  </tr>
  <tr>
    <td align="center"><img src="readme/智能导入.jpg" width="240" alt="智能扫描本地书籍并批量导入"></td>
    <td align="center"><img src="readme/简化排版.jpg" width="240" alt="使用自研排版的电子书正文"></td>
    <td align="center"><img src="readme/表格显示.jpg" width="240" alt="电子书中的表格排版"></td>
  </tr>
  <tr>
    <th align="center">笔记</th>
    <th align="center">听书</th>
    <th align="center">自动阅读</th>
  </tr>
  <tr>
    <td align="center"><img src="readme/笔记.jpg" width="240" alt="选文、高亮与笔记"></td>
    <td align="center"><img src="readme/听书.jpg" width="240" alt="系统语音引擎与听书控制"></td>
    <td align="center"><img src="readme/自动阅读.jpg" width="240" alt="自动阅读与速度设置"></td>
  </tr>
</table>

### Windows 端

<table>
  <tr>
    <th>书架</th>
    <th>双页阅读</th>
  </tr>
  <tr>
    <td><a href="readme/Windows端书架.png"><img src="readme/Windows端书架.png" width="480" alt="Windows 书架中的书籍封面和分组"></a></td>
    <td><a href="readme/Windows端阅读.png"><img src="readme/Windows端阅读.png" width="480" alt="Windows 双页阅读中的正文与跨页表格"></a></td>
  </tr>
  <tr>
    <th>阅读统计</th>
    <th>设置</th>
  </tr>
  <tr>
    <td><a href="readme/Windows端统计.png"><img src="readme/Windows端统计.png" width="480" alt="Windows 阅读统计中的时长趋势、阅读日历和成就"></a></td>
    <td><a href="readme/Windows端设置.png"><img src="readme/Windows端设置.png" width="480" alt="Windows 设置页的双栏布局"></a></td>
  </tr>
</table>

## 翻页帧率对比

这段历史实录包含旧版原书排版，用于展示当时的翻页表现。

<p align="center">
  <img src="readme/帧率对比.gif" width="480" alt="简化排版、原书排版、PDF阅读与微信读书的翻页实录及同步FPS对比">
</p>

## 翻页动画

<table>
  <tr>
    <th align="center">焚书坑儒</th>
    <th align="center">仿真翻页</th>
    <th align="center">覆盖翻页</th>
  </tr>
  <tr>
    <td align="center"><img src="readme/焚书坑儒.gif" width="240" alt="焚书坑儒翻页动画，书页从右侧逐渐烧开，露出下一页"></td>
    <td align="center"><img src="readme/仿真翻页.gif" width="240" alt="仿真翻页实录：书页卷曲、翻动与落下"></td>
    <td align="center"><img src="readme/覆盖翻页.gif" width="240" alt="覆盖翻页实录：当前页滑开，露出下一页"></td>
  </tr>
  <tr>
    <th align="center">无动画</th>
    <th align="center">平移翻页</th>
    <th align="center">滚动</th>
  </tr>
  <tr>
    <td align="center"><img src="readme/无动画.gif" width="240" alt="无动画翻页实录：直接切换到上一页或下一页"></td>
    <td align="center"><img src="readme/平移翻页.gif" width="240" alt="平移翻页实录：相邻书页随手势一起水平移动"></td>
    <td align="center"><img src="readme/滚动.gif" width="240" alt="滚动阅读实录：正文沿竖直方向连续滚动"></td>
  </tr>
</table>

## 开始阅读

在 [Releases](https://github.com/lolipop54/TaleTin/releases) 选择对应系统的安装包。多数 Android 手机和平板可以直接选文件名以 `arm64-v8a.apk` 结尾的安装包。Windows x64 的安装版和便携版都包含内置阅读字体和离线词库。

| 版本 | 文件名中的标记 | 区别与用法 |
| --- | --- | --- |
| Android 完整版 | `full`或没有 | 内置阅读字体和中英文离线词库，安装后即可查词。 |
| Android 基础版 | `basic` | 体积更小，省去内置阅读字体和查词功能。仍可用系统字体、书内字体和自行导入的字体。 |
| Windows 安装版 | `Setup.exe` | 按向导安装。书库数据默认保存在 `%LOCALAPPDATA%\TaleTin`。 |
| Windows 便携版 | `Portable.zip` | 无需安装。完整解压到可写目录，运行 `taletin.exe`。请保留同目录的 `TaleTin.portable` 标记文件和存放书库的 `TaleTin-data` 文件夹。 |

Android 两个版本均按架构分包。除常用的 `arm64-v8a` 外，老旧32位手机选 `armeabi-v7a`，电脑模拟器选 `x86_64`。

### 导入第一本书

两端都支持批量导入，单本文件最大 **2 GB**。

- **Android** 从书架进入「导入书籍」，使用「智能导入」扫描书籍，或切换到「手机目录」自己选择文件。
- **Windows** 把书籍文件拖到书架，或点击导入按钮，在文件选择窗口中多选书籍。

### 检查更新

在「设置 → 关于 → 检查更新」中，点开版本标题即可查看更新日志。没有网络时也能阅读随包附带或已缓存的图文。

安装或升级后首次打开此页时，TaleTin 会向 GitHub 获取公开发布信息。手动检查、补载配图和下载安装包也会访问 GitHub。版本和架构在本机匹配，检查更新时不会上传书库、笔记或设备标识。

发现新版本后，点击「下载更新」。下载并校验完成后，两端都可以用「导出安装包」把文件保存到自己选择的位置。

- **Android** 自动匹配设备架构和当前使用的完整版或基础版。下载后也可点击「安装」，按系统提示完成升级。
- **Windows** 可选择安装版 EXE 或便携版 ZIP。导出后运行安装程序，或解压便携版并保留原有的 `TaleTin-data` 书库目录。

### 格式支持

| 格式 | 当前支持情况 |
| --- | --- |
| TXT | 使用自研排版，支持文字编码与章节识别，包括卷章合写的标题。 |
| EPUB | 可重排书籍使用自研排版，支持图片、表格、书内字体、汉字注音和脚注。 |
| MOBI / AZW3 | 支持未加密、可重排的 MOBI / KF8 / AZW3，使用自研排版。Print Replica 等特殊固定版式暂不支持。 |
| 固定版式 EPUB | 按单页图片顺序展示，不还原复杂的固定版面或双页拼版。 |
| PDF | 可保留原页，也可提取已有文字和图片重新排版。扫描页保留为图片。 |
| CBZ / ZIP | 按文件名自然排序读取 JPG、PNG、WebP、BMP 和 GIF 图片，GIF 只显示首帧。 |

暂不支持加密或带 DRM 的书籍、AZW / KFX、CBR / RAR，以及加密或分卷的 ZIP 压缩包。

### PDF 两种模式的区别

| 能力 | PDF 模式（默认） | 电子书模式 |
| --- | --- | --- |
| 页面显示 | 保留原页的颜色、比例和版面，支持 50%～500% 缩放和阅读主题 | 提取文字和图片后重新排版，可调整字体、间距和阅读主题 |
| 导航 | 页面缩略图、原有大纲、页码和书签 | 电子书的目录、进度与书签 |
| 翻页与滚动 | 自由视图可平移翻页或连续滚动，固定视图还可选择其他翻页效果 | 使用电子书的翻页与滚动设置 |
| 搜索、选文、笔记、听书 | 不提供 | 仅适用于实际提取到的文字 |

在 PDF 模式下，放大后可在页内自由拖动。若想固定放大区域，可在「更多设置」打开「固定视图模式」，缩放后选择「固定视图」。

### 本地数据

- **原书文件**　如果书籍直接引用本地文件，移动、改名或删除原文件可能导致书籍打不开。从书架删除书籍会清除该书的阅读数据、单书设置和缓存，外部原文件会保留。重新导入时会按新书处理。
- **隐私分组**　密码保护的是应用内的分组访问，外部原书文件和导出的备份不会因此加密。请妥善保管这些文件。
- **换机与备份**　TaleTin 没有云同步。换机、卸载或清除应用数据前，请在「设置 → 数据 → 导出备份」保存书库，并把备份放到应用目录之外。「恢复备份」会整体替换当前书库和设置。
- **离线听书**　音色能否离线使用取决于设备上的语音引擎，可以断网试听确认。

## 从源码构建

TaleTin 使用 Flutter 和 Dart 编写界面和阅读逻辑。Android 端通过 Kotlin 访问本地文件和系统语音等功能。Rust 负责 TXT 扫描和 EPUB、MOBI 正文处理，libmobi 读取 MOBI 和 AZW3，HarfBuzz 处理竖排字形，PDFium 负责 PDF 原页、文字和大纲。

### 环境准备

- **Flutter 3.47.2** 自带 Dart，项目要求 Dart `>=3.13.2 <4.0.0`。绘制补丁与 Flutter 引擎版本相关，升级 Flutter 前请先核对补丁。
- **Rust 1.98.1** 已通过本项目构建验证。通过 rustup 安装后，确认终端能运行 `rustc`、`cargo` 和 `rustup`。使用已打包的应用无需安装 Rust。

### Android 打包

Android 构建需要 Android SDK 和与 Gradle 兼容的 JDK，项目的 Java 和 Kotlin 编译目标为 17。NDK 版本由 Flutter 配置指定。先用 `flutter doctor` 检查 Android 工具链。

首次构建前，在项目根目录安装三个 Android 编译目标，并下载锁定的 Rust 依赖。

```bash
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo fetch --locked --manifest-path tools/direct_read_rust/Cargo.toml
```

Flutter 构建时会自动调用 Cargo 和 Android NDK，编译各架构的 Rust、MOBI 和竖排原生库。Cargo 以离线模式编译，更新 `Cargo.lock` 后需重新执行 `cargo fetch`。首次构建还可能联网下载其他依赖。

在项目根目录执行以下命令，生成包含三个架构的完整版 APK。

```bash
flutter pub get
flutter build apk --release
```

APK 输出到 `build/app/outputs/flutter-apk/app-release.apk`。

也可以按架构打包，生成的 APK 都在 `build/app/outputs/flutter-apk/`。

```bash
# 仅 arm64
flutter build apk --release --split-per-abi --target-platform android-arm64

# 按架构生成独立 APK
flutter build apk --release --split-per-abi
```

默认构建包含内置阅读字体和离线词库。要按架构生成与发布包资源配置一致的基础版，使用下面的命令。

```bash
flutter build apk --release --split-per-abi --dart-define=GT_INCLUDE_PRESET_FONTS=false --dart-define=GT_INCLUDE_OFFLINE_DICTIONARY=false --dart-define=GT_INCLUDE_ORIGINAL_LAYOUT=false
```

连接 Android 设备后可用 `flutter run` 调试。在 Windows 上运行依赖本机原生库的测试，还需安装下方的 C++ 工具和 Windows Rust 目标。

### Windows x64 打包

使用 **Visual Studio 2022** 构建。安装「使用 C++ 的桌面开发」工作负载（含 MSVC、CMake 工具和 Windows SDK），并准备 NuGet。生成安装包还需要 PowerShell 7 和 NSIS 3.13。环境配置可参考 [Flutter Windows 环境配置](https://docs.flutter.dev/platform-integration/windows/setup)。

用 `flutter doctor -v` 确认工具链可用，然后在项目根目录用 PowerShell 执行以下命令。

```powershell
rustup target add x86_64-pc-windows-msvc
cargo fetch --locked --target x86_64-pc-windows-msvc --manifest-path tools/direct_read_rust/Cargo.toml
flutter pub get
flutter build windows --release --dart-define=GT_WINDOWS_ISOLATED_TEST_LIBRARY=false --dart-define=GT_INCLUDE_ORIGINAL_LAYOUT=false
```

Release 文件位于 `build/windows/x64/runner/Release/`。运行其中的 `taletin.exe` 可验证构建结果。请保留同目录的 DLL 和 `data/`。

#### 安装了多个 Visual Studio 版本时，如何指定 VS 2022


如果 Flutter 自动选择了其他版本，导致 WebView 插件编译失败，可在完成上面的依赖安装后，用以下命令替代 `flutter build windows --release`。将 `$vs` 改为本机 VS 2022 的安装目录，在能运行 `cmake` 的 PowerShell 中执行。脚本只在本次编译时关闭旧版协程接口的弃用警告。

```powershell
$vs = 'C:\Program Files\Microsoft Visual Studio\2022\Community'
flutter build windows --config-only --release --dart-define=GT_WINDOWS_ISOLATED_TEST_LIBRARY=false --dart-define=GT_INCLUDE_ORIGINAL_LAYOUT=false
cmake -S windows -B build/w130 -G 'Visual Studio 17 2022' -A x64 "-DCMAKE_GENERATOR_INSTANCE=$vs"
$previousCl = $env:CL
try {
  $env:CL = "$previousCl /D_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS"
  cmake --build build/w130 --config Release --target INSTALL --parallel 6
} finally {
  $env:CL = $previousCl
}
```

这时输出目录是 `build/w130/runner/Release/`，调用下面的打包脚本时需额外传入 `-ReleaseDirectory .\build\w130\runner\Release`。

用 [Windows 打包脚本](windows/installer/package-windows.ps1) 生成安装版和便携版。把下面两个路径替换为本机位置。VC++ 运行库目录通常在 Visual Studio 的 `VC/Redist/MSVC/<版本>/x64/Microsoft.VC143.CRT`，其中应有 `msvcp140.dll`、`vcruntime140.dll` 和 `vcruntime140_1.dll`。

```powershell
$nsisCompiler = 'C:\Program Files (x86)\NSIS\makensis.exe'
$vcRuntimeDirectory = 'C:\实际路径\Microsoft.VC143.CRT'

.\windows\installer\package-windows.ps1 `
  -NsisCompiler $nsisCompiler `
  -VcRuntimeDirectory $vcRuntimeDirectory `
  -UnsignedPreview
```

未签名预览包默认输出到 `build/deliverables/windows-<版本>+<构建号>-unsigned/`，包括 `*-Setup-unsigned.exe`、`*-Portable-unsigned.zip` 和 `SHA256SUMS.txt`。便携版完整解压到可写目录后，运行其中的 `taletin.exe`。重复打包可用 `-DeliveryDirectory` 指定新的输出目录。

生成签名包时，去掉 `-UnsignedPreview`，并传入 `-SignToolPath`、`-CertificateThumbprint` 和 `-TimestampUrl`。证书应安装在当前用户或本地计算机的「个人」证书库中，并带有可用私钥。时间戳服务需要支持 RFC 3161。

### 发布前同步更新日志

直接使用上面的 `flutter build` 命令会打包仓库里已有的离线更新记录。发布前如需获取最新记录，先按对应平台的说明准备好工具链和依赖，再在项目根目录用 PowerShell 运行 [发布脚本](tool/build_release.ps1)。以下两条命令按目标平台选用。

```powershell
# Android 完整版，按架构分包
.\tool\build_release.ps1 apk --release --split-per-abi

# Windows x64，生成 Release 目录
.\tool\build_release.ps1 windows --release --dart-define=GT_WINDOWS_ISOLATED_TEST_LIBRARY=false --dart-define=GT_INCLUDE_ORIGINAL_LAYOUT=false
```

脚本会运行 `flutter pub get`，再用 [同步工具](tool/sync_releases.dart) 从 GitHub Releases 获取发布说明和配图，最后将构建参数传给 `flutter build`。Windows 安装版与便携版仍需按上文运行打包脚本。

只更新离线记录时，在项目根目录运行 `dart tool/sync_releases.dart`。同步失败时可沿用上一次完整的离线记录。若要求本次同步必须成功，使用 `dart tool/sync_releases.dart --strict`。提交前请检查 [离线记录](assets/releases/history.json) 和配图，避免将未公开的草稿带入仓库。

### 构建说明

- 保留 `pubspec.lock`，优先使用已锁定的依赖版本。先运行 `flutter pub get`，再按上述命令完整构建目标平台的 Release。发布构建不加 `--no-pub`，由 Flutter 重新生成对应模式的插件注册文件。
- `tools/` 下的 [Rust 正文库](tools/direct_read_rust/README.md)、[MOBI 原生库](tools/mobi_native/README.md) 和 [竖排原生库](tools/vertical_native/) 都参与应用构建。请保留源码、构建钩子、生成的绑定及许可文件。竖排库会自动解压仓库内的 [HarfBuzz 15.0.0 源码包](tools/vertical_native/third_party/README.md)，无需另行安装 HarfBuzz。
- 如果要运行全工程的 `dart analyze`，请先在 `tools/direct_read_rust/`、`tools/mobi_native/` 和 `tools/vertical_native/` 中分别运行 `dart pub get`，以安装各自的开发依赖。
- 默认构建关闭旧版原书排版。需要兼容该模式时可显式传入 `--dart-define=GT_INCLUDE_ORIGINAL_LAYOUT=true`。请保留 [WebView 插件补丁](third_party/flutter_inappwebview_android/README.gt.md)、[导航栏补丁](third_party/curved_navigation_bar/README.gt.md) 和 [绘制补丁](android/texture_draw_patch/README.md)。
- 保留源码中的 `.g.dart`、`.g.kt` 文件及字体预览资源，按现状构建无需先重新生成代码或字体。

## 反馈与参与

欢迎在 [Issues](https://github.com/lolipop54/TaleTin/issues) 反馈问题或提出建议。遇到阅读异常时，请尽量说明应用版本、设备系统、书籍格式和复现步骤。

可在「设置 → 数据 → 导出错误日志」保存日志。日志不会自动上传，公开分享前请先检查并移除个人信息。

也欢迎 Fork 本仓库，改进现有功能或补充其他平台的实现。作者会在时间和精力允许的范围内继续维护 TaleTin。

## 致谢

TaleTin 使用了 Flutter、Riverpod、Drift、flutter_inappwebview、audio_service、Forui、libmobi、HarfBuzz、PDFium 等开源项目，感谢相关开发者的工作。Flutter 依赖见 [pubspec.yaml](pubspec.yaml)，应用内可通过「关于 TaleTin → 查看开源许可」查看依赖许可。

## 开源协议

自 TaleTin v1.2.7 起，采用 [GNU 通用公共许可证第 3 版（GPL-3.0-only）](LICENSE)。Copyright (c) 2026 lolipop54。

GPL-3.0 允许商用和收费分发。向他人分发受 GPL-3.0 约束的应用或修改版本时，应按 GPL-3.0 向接收者提供对应源码。分发 APK 或 Windows 安装包时，应在下载位置提供对应源码的获取方式。

第三方依赖、字体及其他资源遵循各自的许可协议。MOBI 原生适配及 libmobi 使用 LGPL-3.0-or-later，相关声明见 [MOBI 许可](tools/mobi_native/LICENSE)、[libmobi 许可](tools/mobi_native/third_party/libmobi/COPYING)、[GPL 完整文本](tools/mobi_native/third_party/COPYING-GPL-3.0) 和 [miniz 许可](tools/mobi_native/third_party/MINIZ-LICENSE)；PDFium 声明见 [PDFium 许可](assets/licenses/PDFium-LICENSE.txt)。离线词库的来源与许可见 [词库来源及许可](assets/licenses/Offline-dictionary-sources.txt)。请保留这些声明及随源码提供的其他许可文件。

竖排相关声明见 [HarfBuzz 许可](tools/vertical_native/third_party/HarfBuzz-COPYING) 和 [Unicode 数据许可](assets/licenses/Unicode-Data-LICENSE.txt)。

## 支持 TaleTin

在 Android 或 Windows 上打开「设置 → 关于 → 赞赏作者」，可以查看和保存微信赞赏码。

如果 TaleTin 让你读书更顺手，欢迎请我喝杯咖啡，支持项目继续维护。金额随意，谢谢你使用 TaleTin！

<details>
<summary>微信扫码</summary>

<img src="readme/%E5%BE%AE%E4%BF%A1%E5%9B%BE%E7%89%87.jpg" alt="TaleTin 微信赞赏码" width="400">

</details>
