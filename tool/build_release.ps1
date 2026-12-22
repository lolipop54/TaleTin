# 保留 flutter build 的平台、签名与资源开关。发布者可指定同一基础版本的第四段修订号。
$ErrorActionPreference = 'Stop'
if ($args.Count -eq 0 -or $args[0] -notin @('apk','appbundle','windows')) { throw '请指定 apk、appbundle 或 windows 和构建参数' }
Push-Location (Split-Path $PSScriptRoot -Parent)
$savedPath = $env:PATH
try {
    if ($args[0] -eq 'windows' -and !(Get-Command nuget.exe -ErrorAction SilentlyContinue) -and
        (Test-Path -LiteralPath '.dart_tool/windows-build-tools/nuget.exe')) {
        $env:PATH = (Resolve-Path '.dart_tool/windows-build-tools').Path + ';' + $env:PATH
    }
    & flutter pub get
    if ($LASTEXITCODE -ne 0) { throw 'Flutter 依赖准备失败' }
    & dart tool/sync_releases.dart
    if ($LASTEXITCODE -ne 0) { throw '离线更新日志生成失败' }
    $options = @($args)
    if ($env:GT_RELEASE_VERSION) { $options += "--dart-define=GT_RELEASE_VERSION=$env:GT_RELEASE_VERSION" }
    & flutter build @options
    if ($LASTEXITCODE -ne 0) { throw '构建失败' }
} finally {
    $env:PATH = $savedPath
    Pop-Location
}
