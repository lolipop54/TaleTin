# Build the embedded native library with Go 1.26.4+ and NDK r28 / LLVM-MinGW.
param(
    [ValidateSet('windows','android','both')] [string]$Platform = 'both',
    [string]$Ndk = $env:ANDROID_NDK_HOME
)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$root = (Resolve-Path '../..').Path
$out = [IO.Directory]::CreateDirectory("$PSScriptRoot/dist").FullName
$work = [IO.Directory]::CreateDirectory("$root/build/openlist").FullName
$env:CGO_ENABLED = '1'
$env:TEMP = $work
$env:TMP = $work
function Build-OpenListLibrary([string]$destination) {
    go build -mod=readonly -trimpath -buildmode=c-shared '-ldflags=-s -w -extldflags=-Wl,-z,max-page-size=16384' -o $destination .
    if ($LASTEXITCODE -ne 0) { throw "OpenList build failed for $destination" }
}
if ($Platform -ne 'android') {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CC = 'gcc'
    go build -mod=readonly -trimpath -buildmode=c-shared '-ldflags=-s -w' -o "$work/taletin_openlist.dll" .
    if ($LASTEXITCODE -ne 0) {throw 'OpenList Windows build failed'}
    Copy-Item -LiteralPath "$work/taletin_openlist.dll" -Destination $out -Force
}
if ($Platform -ne 'windows') {
    if (!$Ndk) {throw 'Specify -Ndk or ANDROID_NDK_HOME'}
    $env:GOOS = 'android'
    $aar = [IO.Directory]::CreateDirectory("$work/aar").FullName
    foreach ($abi in @(
        @('arm64-v8a','arm64','aarch64-linux-android'),
        @('armeabi-v7a','arm','armv7a-linux-androideabi'),
        @('x86_64','amd64','x86_64-linux-android')
    )) {
        $env:GOARCH = $abi[1]
        $env:CC = "$Ndk/toolchains/llvm/prebuilt/windows-x86_64/bin/$($abi[2])24-clang.cmd"
        Build-OpenListLibrary "$work/$($abi[1])/libtaletin_openlist.so"
        $dir = [IO.Directory]::CreateDirectory("$aar/jni/$($abi[0])")
        Copy-Item -LiteralPath "$work/$($abi[1])/libtaletin_openlist.so" -Destination $dir.FullName -Force
    }
    [IO.File]::WriteAllText("$aar/AndroidManifest.xml",'<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="app.taletin.openlist"><uses-sdk android:minSdkVersion="24"/></manifest>')
    [void][IO.Directory]::CreateDirectory("$aar/assets/licenses")
    Copy-Item -LiteralPath "$PSScriptRoot/LICENSE.OpenList.txt" -Destination "$aar/assets/licenses" -Force
    tar.exe -a -cf "$work/openlist.zip" -C $aar AndroidManifest.xml jni assets
    if ($LASTEXITCODE -ne 0) {throw 'OpenList AAR packaging failed'}
    Copy-Item -LiteralPath "$work/openlist.zip" -Destination "$out/openlist.aar" -Force
}
