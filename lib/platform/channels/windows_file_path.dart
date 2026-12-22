/// 传给 Win32 的绝对路径。长路径前缀要求全程使用反斜杠，包括书内资源名。
String windowsLongPath(String absolutePath) {
  final path = absolutePath.replaceAll('/', r'\');
  if (path.startsWith(r'\\?\')) return path;
  if (path.startsWith(r'\\')) return r'\\?\UNC\' + path.substring(2);
  return r'\\?\' + path;
}
