import 'package:flutter/services.dart';

import '../../domain/models/tts_settings.dart';
import '../../domain/models/tts_state.dart';

/// 保留本次请求的音色清单。切回原引擎或再次检测后，日志仍对应出错的那一次。
class ListeningVoiceFailure extends StateError {
  ListeningVoiceFailure(
    super.message, {
    required this.stage,
    required this.requested,
    this.enginePackage,
    this.voices,
    this.rejected,
    this.cause,
  });

  final String stage;
  final TtsSettings requested;
  final String? enginePackage;
  // null 表示没有取得清单，空列表表示系统确实返回了零个音色。
  final List<OfflineVoice>? voices;
  final OfflineVoice? rejected;
  final Object? cause;

  @override
  String toString() => message;

  Map<String, Object?> get diagnostics {
    final listed = voices;
    final original = cause;
    return {
      'stage': stage,
      'requestedEngine': requested.enginePackage ?? '系统默认',
      'enginePackage': enginePackage,
      if (requested.voiceId != null) ...{
        'requestedVoiceId': requested.voiceId,
        'requestedLocale': requested.locale,
      },
      if (rejected case final v?) 'rejectedVoice': _describe(v),
      if (listed != null) ...{
        'returnedVoiceCount': listed.length,
        'returnedLocales': listed.map((v) => v.locale).toSet().toList(),
        if (stage == 'selectVoice')
          'selectionFailure': _selectionFailure(listed),
        'chineseVoices': [
          for (final v in listed)
            if (v.isChinese) _describe(v),
        ],
        if (requested.voiceId != null)
          'requestedVoiceMatches': [
            for (final v in listed)
              if (requested.matchesVoice(v)) _describe(v),
          ],
      },
      if (original is PlatformException)
        'originalError': {
          'type': original.code,
          'message': original.message,
          if (original.details != null) 'details': original.details,
          if (original.stacktrace != null) 'stack': original.stacktrace,
        }
      else if (original != null)
        'originalError': {
          'type': original.runtimeType.toString(),
          'message': original.toString(),
        },
    };
  }

  String _selectionFailure(List<OfflineVoice> listed) {
    if (listed.isEmpty) return '引擎返回了空列表';
    if (requested.voiceId != null) {
      return listed.any(requested.matchesVoice)
          ? '已保存的音色仍在列表中，但无法离线使用'
          : '没有与已保存的引擎、音色编号和语言完全匹配的音色';
    }
    return listed.any((v) => v.isChinese)
        ? '返回的中文音色都需要联网或尚未安装'
        : '引擎返回的音色中没有中文语言标签';
  }

  Map<String, Object?> _describe(OfflineVoice v) => {
    'id': v.voiceId,
    'name': v.displayName,
    'locale': v.locale,
    'requiresNetwork': v.requiresNetwork,
    'installed': v.isInstalled,
    'unavailableReasons': [
      if (v.requiresNetwork) '需要联网',
      if (!v.isInstalled) '语音数据未安装',
      if (identical(v, rejected)) '引擎未能设置此音色',
    ],
  };
}
