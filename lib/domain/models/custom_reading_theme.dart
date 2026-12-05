/// 24 位 RGB，浅色和深色分别保存，两个平台共用。
typedef ReadingColors = ({int text, int background, int link});

class CustomReadingTheme {
  const CustomReadingTheme({
    required this.id,
    required this.label,
    required this.light,
    required this.dark,
  });
  final String id, label;
  final ReadingColors light, dark;

  Map<String, Object> toJson() {
    Map<String, int> encode(ReadingColors colors) => {
      'text': colors.text,
      'background': colors.background,
      'link': colors.link,
    };
    return {
      'id': id,
      'label': label,
      'light': encode(light),
      'dark': encode(dark),
    };
  }

  static CustomReadingTheme? fromJson(Object? value) {
    ReadingColors? decode(Object? value) {
      if (value case {'text': int t, 'background': int b, 'link': int l}
          when [t, b, l].every((rgb) => rgb >= 0 && rgb <= 0xffffff)) {
        return (text: t, background: b, link: l);
      }
      return null;
    }

    if (value case {
      'label': String name,
      'light': final day,
      'dark': final night,
    }) {
      final light = decode(day), dark = decode(night);
      if (name.trim().isNotEmpty && light != null && dark != null) {
        // 第一版用名称派生 ID。读回其原 ID，改名也不会失去当前选择。
        final label = name.trim();
        final stored = value['id'];
        return CustomReadingTheme(
          id: stored is String ? stored : 'custom:${label.toLowerCase()}',
          label: label,
          light: light,
          dark: dark,
        );
      }
    }
    return null;
  }
}
