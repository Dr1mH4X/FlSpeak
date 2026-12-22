import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 提示的语义。错误映射为 `BannerLevel.error`，操作结果映射为 `BannerLevel.info`。
enum NoticeTone { error, info }

/// 核心层使用的稳定提示码，由界面层按当前 locale 翻译成用户可见文案。
enum NoticeCode {
  screenShareAudioEchoWarning,
  screenShareWindowAudioUnavailable,
  screenShareAudioEnded,
}

/// 瞬时提示点击后触发的导航动作。
enum NoticeAction { openImageUploadSettings }

/// 一条瞬时提示。`id` 每次展示都递增，让宿主桥接识别新提示并重新触发横幅。
@immutable
class AppNotice {
  const AppNotice({
    required this.id,
    required this.message,
    required this.tone,
    this.code,
    this.action,
  });

  final int id;
  final String message;
  final NoticeTone tone;
  final NoticeCode? code;
  final NoticeAction? action;
}

/// 页面级瞬时提示的门面入口，按新到旧保留最近几条供横幅宿主消费。
///
/// 只保存要展示的文案；持久状态（连接态、设备就绪、身份提升）仍留在
/// `SessionView` 与各自的页面组件里。
class NoticeCenter extends Notifier<List<AppNotice>> {
  static const limit = 3;

  var _nextId = 0;

  /// 已交给横幅宿主的最大提示 id。宿主重建后从这里继续，避免重放历史提示。
  var _forwardedId = -1;

  int get forwardedId => _forwardedId;

  void markForwarded(int id) {
    if (id > _forwardedId) {
      _forwardedId = id;
    }
  }

  @override
  List<AppNotice> build() => const [];

  void show(
    String message, {
    NoticeTone tone = NoticeTone.error,
    NoticeAction? action,
  }) {
    final text = message.trim();
    if (text.isEmpty) {
      return;
    }
    // 同文案同 tone 同 action 视为同一条：换新 id 插到队首，让 BannerHost 重新计时。
    state = [
      AppNotice(id: _nextId++, message: text, tone: tone, action: action),
      for (final notice in state)
        if (notice.code != null ||
            notice.message != text ||
            notice.tone != tone ||
            notice.action != action)
          notice,
    ].take(limit).toList();
  }

  void showCode(
    NoticeCode code, {
    NoticeTone tone = NoticeTone.info,
    NoticeAction? action,
  }) {
    state = [
      AppNotice(
        id: _nextId++,
        message: '',
        tone: tone,
        code: code,
        action: action,
      ),
      for (final notice in state)
        if (notice.code != code ||
            notice.tone != tone ||
            notice.action != action)
          notice,
    ].take(limit).toList();
  }
}

final noticeCenterProvider = NotifierProvider<NoticeCenter, List<AppNotice>>(
  NoticeCenter.new,
);
