import 'dart:async';

import '../../../core/diagnostics/app_errors.dart';
import '../../../core/errors/listening_voice_failure.dart';
import '../../../domain/models/tts_settings.dart';
import '../../../domain/models/tts_state.dart';
import '../../../domain/repositories/tts_settings_repository.dart';
import '../../../domain/services/tts_engine.dart';
import 'listening_audio_focus.dart';

/// 音色枚举、试听和设置应用的协作者。
///
/// 它只操作引擎与设置，不决定播放/暂停、不发布听书状态，也不持有任务版本。
class ListeningSettings {
  ListeningSettings(this.engine, this.repository, {this.audioFocus});
  final TtsEngine engine;
  final TtsSettingsRepository? repository;
  final ListeningAudioFocus? audioFocus;
  TtsSettings value = const TtsSettings();
  OfflineVoice? voice;
  List<OfflineVoice> voices = const [];

  Future<List<TtsEngineInfo>> listEngines() => engine.listEngines();

  /// 浏览其它引擎后恢复正文正在使用的配置，不能悄悄替换音色。
  Future<List<OfflineVoice>> detectVoices(
    String? enginePackage, {
    bool Function()? canRestore,
  }) async {
    Object? detectionError;
    StackTrace? detectionStack;
    try {
      final requested = TtsSettings(enginePackage: enginePackage);
      final result = await _readVoices(requested);
      // 音色页允许选择非中文音色。所有选项都不可用时，保留本次检测的现场。
      if (!result.voices.any((v) => v.isInstalled && !v.requiresNetwork)) {
        AppErrors.report(
          ListeningVoiceFailure(
            '该引擎没有可选的离线音色',
            stage: 'detectVoices',
            requested: requested,
            enginePackage: result.enginePackage,
            voices: result.voices,
          ),
          StackTrace.current,
          operation: '检测听书音色',
          notify: false,
        );
      }
      return result.voices;
    } catch (error, stack) {
      detectionError = error;
      detectionStack = stack;
      rethrow;
    } finally {
      // 已切到另一个检测时，旧任务不能再连接原引擎，拖住最新选择。
      if (voice != null && (canRestore?.call() ?? true)) {
        try {
          await apply(value);
        } catch (error) {
          // 恢复失败会取代正在抛出的检测异常，两者都要能从日志中找到。
          if (detectionError != null) {
            AppErrors.report(
              detectionError,
              detectionStack!,
              operation: '检测听书音色失败',
              notify: false,
            );
          }
          rethrow;
        }
      }
    }
  }

  ListeningVoicePreview beginPreview(
    String id, {
    Duration timeout = const Duration(seconds: 20),
  }) {
    final done = Completer<void>();
    final subscription = engine.events.listen((event) {
      if (event.id != id || done.isCompleted) return;
      if (event is TtsDoneEvent) done.complete();
      if (event is TtsFailedEvent || event is TtsStoppedEvent) {
        done.completeError(StateError('试听未完成，请重新检测音色'));
      }
    });
    final completed = done.future.timeout(timeout);
    unawaited(completed.catchError((Object _) {}));
    return ListeningVoicePreview._(subscription, done, completed);
  }

  void validatePreview(OfflineVoice selected) {
    if (selected.requiresNetwork || !selected.isInstalled) {
      throw StateError('请先安装离线语音数据');
    }
  }

  Future<void> startPreview(
    OfflineVoice selected,
    String id, {
    required bool Function() canSpeak,
  }) async {
    validatePreview(selected);
    final requested = TtsSettings.selected(selected, value.speed);
    final enginePackage = await _initialize(requested);
    await _setVoice(selected, requested, enginePackage);
    await engine.setRate(value.speed);
    await audioFocus?.acquire();
    if (canSpeak()) await engine.speak(id, '这是离线听书试听，请确认声音是否清晰。');
  }

  Future<void> finishPreview() async {
    await engine.stop();
    await audioFocus?.release();
    if (voice != null) await apply(value);
  }

  Future<void> prepare() async {
    value = await repository?.load() ?? value;
    voice = await apply(value);
    await repository?.save(TtsSettings.selected(voice!, value.speed));
    value = TtsSettings.selected(voice!, value.speed);
  }

  Future<void> change({OfflineVoice? selected, double? rate}) async {
    if (voice == null) value = await repository?.load() ?? value;
    final previous = value;
    final requested = selected == null
        ? TtsSettings(
            enginePackage: value.enginePackage,
            voiceId: value.voiceId,
            locale: value.locale,
            speed: rate ?? value.speed,
          )
        : TtsSettings.selected(selected, rate ?? value.speed);
    try {
      final actual = await apply(requested);
      final next = TtsSettings.selected(actual, requested.speed);
      await repository?.save(next);
      value = next;
      voice = actual;
    } catch (error, stack) {
      // 平台切换与落库任一步失败，回滚引擎；旧偏好仅在全部成功后替换。
      if (voice != null) {
        try {
          voice = await apply(previous);
        } catch (rollback, rollbackStack) {
          voice = null;
          AppErrors.report(error, stack, operation: '更改听书音色失败', notify: false);
          AppErrors.report(
            rollback,
            rollbackStack,
            operation: '恢复听书音色失败',
            notify: false,
          );
          throw StateError('设置失败：$error；原音色恢复失败：$rollback');
        }
      }
      rethrow;
    }
  }

  Future<String> _initialize(TtsSettings requested) async {
    final TtsInitOutcome init;
    try {
      init = await engine.initialize(enginePackage: requested.enginePackage);
    } catch (error, stack) {
      Error.throwWithStackTrace(
        ListeningVoiceFailure(
          '语音引擎初始化失败',
          stage: 'initialize',
          requested: requested,
          cause: error,
        ),
        stack,
      );
    }
    if (!init.ok) {
      throw ListeningVoiceFailure(
        init.message ?? '语音引擎初始化失败',
        stage: 'initialize',
        requested: requested,
      );
    }
    return init.enginePackage;
  }

  Future<({String enginePackage, List<OfflineVoice> voices})> _readVoices(
    TtsSettings requested,
  ) async {
    final enginePackage = await _initialize(requested);
    try {
      return (enginePackage: enginePackage, voices: await engine.listVoices());
    } catch (error, stack) {
      Error.throwWithStackTrace(
        ListeningVoiceFailure(
          '读取音色列表失败，请重新检测或切换语音引擎',
          stage: 'listVoices',
          requested: requested,
          enginePackage: enginePackage,
          cause: error,
        ),
        stack,
      );
    }
  }

  Future<OfflineVoice> apply(TtsSettings requested) async {
    voices = const [];
    final result = await _readVoices(requested);
    voices = List.unmodifiable(result.voices);
    final selected = voices
        .where(
          (v) =>
              !v.requiresNetwork &&
              v.isInstalled &&
              (requested.voiceId == null
                  ? v.isChinese
                  : requested.matchesVoice(v)),
        )
        .firstOrNull;
    if (selected == null) {
      throw ListeningVoiceFailure(
        requested.voiceId == null
            ? '没有已安装的离线中文音色，请在系统语音设置安装后重新检测'
            : '已保存的离线音色不可用，请重新选择或安装语音数据',
        stage: 'selectVoice',
        requested: requested,
        enginePackage: result.enginePackage,
        voices: voices,
      );
    }
    await _setVoice(selected, requested, result.enginePackage, listed: voices);
    await engine.setRate(requested.speed);
    return selected;
  }

  Future<void> _setVoice(
    OfflineVoice selected,
    TtsSettings requested,
    String enginePackage, {
    List<OfflineVoice>? listed,
  }) async {
    ListeningVoiceFailure rejected([Object? cause]) => ListeningVoiceFailure(
      '语音引擎未能设置所选音色，请重新选择或安装语音数据',
      stage: 'setVoice',
      requested: requested,
      enginePackage: enginePackage,
      voices: listed,
      rejected: selected,
      cause: cause,
    );
    final bool accepted;
    try {
      accepted = await engine.setVoice(
        selected.voiceId,
        locale: selected.locale,
      );
    } catch (error, stack) {
      Error.throwWithStackTrace(rejected(error), stack);
    }
    if (!accepted) throw rejected();
  }
}

/// 一次试听的临时事件监听；主播放事件仍只由 ListeningController 消费。
class ListeningVoicePreview {
  ListeningVoicePreview._(this._subscription, this._done, this.completed);

  final StreamSubscription<TtsEngineEvent> _subscription;
  final Completer<void> _done;
  final Future<void> completed;

  Future<void> close() async {
    await _subscription.cancel();
    if (!_done.isCompleted) _done.complete();
  }
}
