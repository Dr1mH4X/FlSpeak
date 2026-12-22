import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Checkbox,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/rendering.dart'
    show
        RenderProxyBox,
        ScrollDirection,
        Selectable,
        SelectedContent,
        SelectionRegistrar;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../../../core/image_host.dart';
import '../../../core/models.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart' hide Divider;
import '../../../widgets/progress_ring.dart';
import 'media_viewer.dart';
import 'message_content.dart';

import 'chat_format.dart';

export 'chat_format.dart'
    show
        formatChatMessageForQuote,
        formatChatMessagesForCopy,
        formatChatSelectionForCopy;

part 'chat_composer.dart';
part 'chat_compact_bar.dart';
part 'chat_message_list.dart';

/// 频道消息：居中的消息流 + 底部胶囊输入框。
///
/// 消息不做气泡：原型的聊天是可读的长文流，气泡会把每行都切碎。
/// 输入框左侧选择本频道、服务器或在线私聊收件人。
class ChatPane extends StatefulWidget {
  const ChatPane({
    required this.channelName,
    required this.messages,
    required this.scope,
    required this.canSendChannel,
    required this.busy,
    required this.onScopeChanged,
    required this.onSend,
    required this.recipients,
    required this.recipientUid,
    required this.onRecipientChanged,
    this.channelId,
    this.selfClientId,
    this.selfChannelId,
    this.recipientId,
    this.onRecipientSelected,
    this.unreadScopes = const <ChatScope>{},
    this.unreadPeers = const <String>{},
    this.typingPeers = const <TypingPeerView>[],
    this.onTypingComposing,
    this.onDirectChatClosed,
    this.now,
    this.description = '',
    this.onPickImage,
    this.onPasteImage,
    this.onUploadImage,
    this.onMessagesCopied,
    this.avatarBuilder,
    this.initialDraft,
    this.onDraftChanged,
    super.key,
  });

  final int? channelId;
  final String channelName;
  final List<ChatMessage> messages;
  final ChatScope scope;
  final bool canSendChannel;
  final bool busy;
  final ValueChanged<ChatScope> onScopeChanged;
  final Future<bool> Function(String) onSend;
  final int? selfClientId;
  final int? selfChannelId;
  final List<ClientView> recipients;
  final String? recipientUid;
  final int? recipientId;
  final ValueChanged<String> onRecipientChanged;
  final ValueChanged<ClientView>? onRecipientSelected;

  /// 当前范围之外收到消息的来源，由输入框范围按钮提示。
  final Set<ChatScope> unreadScopes;
  final Set<String> unreadPeers;
  final List<TypingPeerView> typingPeers;
  final ValueChanged<int>? onTypingComposing;
  final ValueChanged<int>? onDirectChatClosed;
  final DateTime Function()? now;
  final String description;
  final Future<PickedChatImage?> Function()? onPickImage;
  final Future<ChatImagePasteResult> Function()? onPasteImage;
  final Future<String?> Function(
    Uint8List, {
    ImageUploadProgressCallback? onProgress,
  })?
  onUploadImage;
  final VoidCallback? onMessagesCopied;
  final Widget Function(ChatMessage message)? avatarBuilder;
  final TextEditingValue? initialDraft;
  final ValueChanged<TextEditingValue>? onDraftChanged;

  @override
  State<ChatPane> createState() => _ChatPaneState();
}

const _contentMaxWidth = Sizes.chatContent;

abstract class _ChatPaneStateBase extends State<ChatPane> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _selectionFocus = FocusNode();
  final _scroll = ScrollController();
  final _dockInset = ValueNotifier<double>(90);
  final _chatSelectionDelegate = _ChatSelectionDelegate();
  final _compactBottomBarKey = GlobalKey<_CompactWorkspaceBottomBarState>();
  int _scrollRequest = 0;
  bool _followingMessages = true;
  bool _scrollingToEnd = false;
  ChatMessage? _animatedMessage;

  bool _selecting = false;
  final Set<ChatMessage> _selectedMessages = <ChatMessage>{};
  String _dragSelection = '';

  bool _sending = false;
  bool _uploadingImage = false;
  double? _uploadProgress;
  bool _restoringDraft = false;
  bool _clearingAfterSend = false;
  String _lastObservedText = '';
  DateTime? _lastComposingSentAt;
  int? _lastComposingRecipientId;
  PickedChatImage? _image;
  String? _uploadedImageUrl;
  final _drafts = <_DraftTarget, _ComposerDraft>{};

  static const Duration _typingThrottle = Duration(seconds: 4);
  static const Duration _directCloseWindow = Duration(seconds: 6);

  DateTime _currentTime() => widget.now?.call() ?? DateTime.now();

  _DraftTarget _target(ChatPane pane) => (
    scope: pane.scope,
    uid: pane.scope == ChatScope.direct ? pane.recipientUid : null,
    clientId: pane.scope == ChatScope.direct ? pane.recipientId : null,
    channelId: pane.scope == ChatScope.channel ? pane.channelId : null,
    channelFallback: pane.scope == ChatScope.channel && pane.channelId == null
        ? pane.channelName
        : '',
  );

  _ComposerDraft _snapshot() => _ComposerDraft(
    value: _input.value,
    image: _image,
    uploadedUrl: _uploadedImageUrl,
  );

  Future<void> _selectImage(Future<PickedChatImage?> Function() pick) async {
    if (_sending || widget.busy) return;
    final destination = _target(widget);
    final draft = _snapshot();
    setState(() => _sending = true);
    try {
      final image = await pick();
      if (mounted && image != null) {
        setState(() {
          if (destination == _target(widget)) {
            _image = image;
            _uploadedImageUrl = null;
          } else {
            _drafts[destination] = _ComposerDraft(
              value: draft.value,
              image: image,
            );
          }
        });
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  ClientView? get _selectedRecipient {
    if (widget.recipientId != null) {
      for (final peer in widget.recipients) {
        if (peer.id == widget.recipientId && peer.uid == widget.recipientUid) {
          return peer;
        }
      }
      return null;
    }
    final matches = widget.recipients
        .where((peer) => peer.uid == widget.recipientUid)
        .toList();
    return matches.length == 1 ? matches.first : null;
  }

  bool get _canSend => switch (widget.scope) {
    ChatScope.server => true,
    ChatScope.channel => widget.canSendChannel,
    ChatScope.direct => _selectedRecipient != null,
  };

  @override
  void initState() {
    super.initState();
    if (widget.initialDraft != null) {
      _input.value = widget.initialDraft!;
    }
    _lastObservedText = _input.text;
    _input.addListener(_handleInputChanged);
    _recipientName = _selectedRecipient?.nickname;
    _scheduleScrollToEnd();
  }

  void _handleInputChanged() {
    if (_restoringDraft) return;
    widget.onDraftChanged?.call(_input.value);
    final currentText = _input.text;
    final textChanged = currentText != _lastObservedText;
    _lastObservedText = currentText;
    if (!textChanged || _clearingAfterSend) {
      return;
    }
    if (widget.scope != ChatScope.direct || currentText.trim().isEmpty) {
      return;
    }
    final recipient = _selectedRecipient;
    if (recipient == null) {
      return;
    }
    final now = _currentTime();
    final withinThrottle =
        _lastComposingRecipientId == recipient.id &&
        _lastComposingSentAt != null &&
        now.difference(_lastComposingSentAt!) < _typingThrottle;
    if (withinThrottle) {
      return;
    }
    _lastComposingRecipientId = recipient.id;
    _lastComposingSentAt = now;
    widget.onTypingComposing?.call(recipient.id);
  }

  void _notifyDirectChatClosedIfRecent() {
    final recipientId = _lastComposingRecipientId;
    final sentAt = _lastComposingSentAt;
    _lastComposingRecipientId = null;
    _lastComposingSentAt = null;
    if (recipientId == null || sentAt == null) {
      return;
    }
    if (_currentTime().difference(sentAt) < _directCloseWindow) {
      widget.onDirectChatClosed?.call(recipientId);
    }
  }

  String? _activeTypingDisplayName() {
    if (widget.scope != ChatScope.direct || widget.typingPeers.isEmpty) {
      return null;
    }
    final selected = _selectedRecipient;
    if (selected != null) {
      for (final peer in widget.typingPeers) {
        if (peer.clientId == selected.id) {
          return selected.nickname;
        }
      }
      return null;
    }
    final uid = widget.recipientUid;
    if (uid == null || uid.isEmpty) {
      return null;
    }
    for (final peer in widget.typingPeers) {
      if (peer.uid == uid) {
        return _recipientName;
      }
    }
    return null;
  }

  /// 私聊对象离线后仍保留会话标题，历史还能读。
  String? _recipientName;

  String _commandPrefixFor(ClientView bot) {
    final prefix = bot.botCommandPrefix;
    return (prefix != null && prefix.isNotEmpty) ? prefix : '/';
  }

  List<ClientView> get _commandBots {
    switch (widget.scope) {
      case ChatScope.direct:
        final recipient = _selectedRecipient;
        if (recipient == null || recipient.botCommands.isEmpty) {
          return const [];
        }
        return [recipient];
      case ChatScope.channel:
        if (!widget.canSendChannel || widget.selfChannelId == null) {
          return const [];
        }
        return widget.recipients
            .where(
              (peer) =>
                  peer.channelId == widget.selfChannelId &&
                  peer.id != widget.selfClientId &&
                  peer.botCommands.isNotEmpty,
            )
            .toList();
      case ChatScope.server:
        return const [];
    }
  }

  @override
  void didUpdateWidget(ChatPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = _target(oldWidget);
    final current = _target(widget);
    final changed = previous != current;
    final recipient = _selectedRecipient;
    if (recipient != null) {
      _recipientName = recipient.nickname;
    } else if (oldWidget.recipientUid != widget.recipientUid) {
      _recipientName = null;
    }
    if (oldWidget.scope == ChatScope.direct &&
        (widget.scope != ChatScope.direct ||
            oldWidget.recipientUid != widget.recipientUid ||
            oldWidget.recipientId != widget.recipientId)) {
      _notifyDirectChatClosedIfRecent();
    }
    if (changed) {
      if (_input.text.isNotEmpty || _image != null) {
        _drafts[previous] = _snapshot();
      }
      final draft =
          _drafts.remove(current) ??
          (widget.initialDraft != null
              ? _ComposerDraft(value: widget.initialDraft!)
              : const _ComposerDraft());
      _restoringDraft = true;
      _input.value = draft.value;
      _lastObservedText = draft.value.text;
      _restoringDraft = false;
      _image = draft.image;
      _uploadedImageUrl = draft.uploadedUrl;
      _selecting = false;
      _selectedMessages.clear();
      _dragSelection = '';
    } else if (_selectedMessages.isNotEmpty) {
      final visible = widget.messages.toSet();
      _selectedMessages.removeWhere((m) => !visible.contains(m));
    }
    final latest = widget.messages.lastOrNull;
    final newMessage =
        latest != null && !identical(latest, oldWidget.messages.lastOrNull);
    if (!changed && newMessage) {
      _animatedMessage = latest;
    } else if (changed) {
      _animatedMessage = null;
    }
    final following =
        _followingMessages &&
        (!_scroll.hasClients ||
            _scroll.position.userScrollDirection == ScrollDirection.idle);
    if (changed || (newMessage && (following || latest.fromSelf))) {
      _scheduleScrollToEnd();
    }
  }

  @override
  void dispose() {
    _notifyDirectChatClosedIfRecent();
    _input.removeListener(_handleInputChanged);
    _input.dispose();
    _focus.dispose();
    _selectionFocus.dispose();
    _scroll.dispose();
    _dockInset.dispose();
    _chatSelectionDelegate.dispose();
    super.dispose();
  }

  void _enterSelectionMode(ChatMessage initial) {
    _focus.unfocus();
    setState(() {
      _selecting = true;
      _dragSelection = '';
      _selectedMessages
        ..clear()
        ..add(initial);
    });
    _selectionFocus.requestFocus();
  }

  void _exitSelectionMode() {
    if (!_selecting) return;
    setState(() {
      _selecting = false;
      _selectedMessages.clear();
    });
  }

  void _toggleMessageSelection(ChatMessage message) {
    setState(() {
      if (!_selectedMessages.remove(message)) {
        _selectedMessages.add(message);
      }
    });
  }

  Future<void> _copyText(String text) async {
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      widget.onMessagesCopied?.call();
    }
  }

  Future<void> _copyMessages(List<ChatMessage> messages) async {
    final formatted = formatChatMessagesForCopy(messages);
    await _copyText(formatted);
  }

  Future<void> _copySelectedMessages() async {
    if (_selectedMessages.isEmpty) return;
    final ordered = [
      for (final message in widget.messages)
        if (_selectedMessages.contains(message)) message,
    ];
    await _copyMessages(ordered);
    if (mounted) _exitSelectionMode();
  }

  void _quoteMessage(ChatMessage message) {
    if (!_canSend) return;
    final quote = formatChatMessageForQuote(message);
    if (quote.isEmpty) return;
    final existing = _input.text;
    final nextText = existing.trim().isEmpty
        ? quote
        : '$quote${existing.replaceFirst(RegExp(r'^\n+'), '')}';
    _input.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
    _compactBottomBarKey.currentState?.switchToTextInput();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _canSend) {
        _focus.requestFocus();
      }
    });
  }

  KeyEventResult _handleSelectionKeyEvent(FocusNode node, KeyEvent event) {
    if (!_selecting || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _exitSelectionMode();
      return KeyEventResult.handled;
    }
    final keyboard = HardwareKeyboard.instance;
    final isApple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    final isCopyShortcut =
        event.logicalKey == LogicalKeyboardKey.keyC &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed &&
        (isApple
            ? keyboard.isMetaPressed && !keyboard.isControlPressed
            : keyboard.isControlPressed && !keyboard.isMetaPressed);
    if (isCopyShortcut && _selectedMessages.isNotEmpty) {
      unawaited(_copySelectedMessages());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handleDockHeightChanged(double height) {
    if (!mounted || (height - _dockInset.value).abs() <= 0.5) {
      return;
    }
    final grew = height > _dockInset.value;
    _dockInset.value = height;
    if (grew &&
        _followingMessages &&
        _scroll.hasClients &&
        _scroll.position.userScrollDirection == ScrollDirection.idle) {
      _scheduleScrollToEnd();
    }
  }

  void _scheduleScrollToEnd() {
    final request = ++_scrollRequest;
    _followingMessages = true;
    _scrollingToEnd = true;

    void follow(Duration _) async {
      if (!mounted || request != _scrollRequest || !_scroll.hasClients) {
        return;
      }
      if (_scroll.position.extentAfter < 1) {
        _scrollingToEnd = false;
        return;
      }
      final target = _scroll.position.maxScrollExtent;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(target);
      } else {
        await _scroll.animateTo(
          target,
          duration: Motion.effectsFast,
          curve: Motion.effectsFastCurve,
        );
      }
      if (mounted && request == _scrollRequest) {
        _scrollingToEnd = false;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback(follow);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _send() async {
    final draft = _input.value;
    final destination = _target(widget);
    final send = widget.onSend;
    var text = draft.text.trim();
    final image = _image;
    var uploadedUrl = _uploadedImageUrl;
    if ((text.isEmpty && image == null) ||
        widget.busy ||
        _sending ||
        !_canSend) {
      return;
    }
    if ((ModalRoute.of(context)?.isCurrent ?? false) && !_focus.hasFocus) {
      _focus.requestFocus();
    }
    if (widget.scope == ChatScope.direct) {
      _lastComposingRecipientId = null;
      _lastComposingSentAt = null;
    }
    _clearingAfterSend = true;
    _input.clear();
    _lastObservedText = '';
    _clearingAfterSend = false;
    setState(() {
      _sending = true;
      _image = null;
      _uploadedImageUrl = null;
    });

    void restoreDraft() {
      if (!mounted) return;
      if (destination == _target(widget)) {
        if (_input.text.isEmpty && _image == null) {
          _input.value = draft;
          setState(() {
            _image = image;
            _uploadedImageUrl = uploadedUrl;
          });
        }
      } else {
        _drafts.putIfAbsent(
          destination,
          () => _ComposerDraft(
            value: draft,
            image: image,
            uploadedUrl: uploadedUrl,
          ),
        );
      }
    }

    var sent = false;
    try {
      if (image != null) {
        if (uploadedUrl == null) {
          setState(() {
            _uploadingImage = true;
            _uploadProgress = null;
          });
          uploadedUrl = await widget.onUploadImage?.call(
            image.bytes,
            onProgress: (progress) {
              if (mounted && _uploadingImage) {
                setState(() => _uploadProgress = progress);
              }
            },
          );
        }
        if (!mounted || uploadedUrl == null || destination != _target(widget)) {
          return;
        }
        text = [if (text.isNotEmpty) text, '![](<$uploadedUrl>)'].join('\n');
      }
      sent = await send(text);
    } finally {
      if (!sent) {
        restoreDraft();
      }
      if (mounted) {
        setState(() {
          _sending = false;
          _uploadingImage = false;
          _uploadProgress = null;
        });
      }
    }
  }

  Future<void> _pasteFromClipboard() async {
    final paste = widget.onPasteImage;
    if (paste == null || _sending || widget.busy || !_canSend) return;
    final destination = _target(widget);
    final draft = _snapshot();
    setState(() => _sending = true);
    ChatImagePasteResult result = (handled: false, image: null);
    try {
      result = await paste();
      if (mounted && result.image != null) {
        setState(() {
          if (destination == _target(widget)) {
            _image = result.image;
            _uploadedImageUrl = null;
          } else {
            _drafts[destination] = _ComposerDraft(
              value: draft.value,
              image: result.image,
            );
          }
        });
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
    if (!mounted || result.handled || destination != _target(widget)) {
      return;
    }
    final focusContext = _focus.context;
    if (focusContext != null && focusContext.mounted) {
      Actions.maybeInvoke<PasteTextIntent>(
        focusContext,
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
    }
  }

  /// 回车发送、Shift+回车换行，以及 Cmd/Ctrl+V 直接粘贴图片；
  /// 输入法组词期间的回车交给输入法提交候选。
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final isApple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    final isPasteShortcut =
        widget.onPasteImage != null &&
        event.logicalKey == LogicalKeyboardKey.keyV &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed &&
        (isApple
            ? keyboard.isMetaPressed && !keyboard.isControlPressed
            : keyboard.isControlPressed && !keyboard.isMetaPressed);
    if (isPasteShortcut) {
      if (event is KeyDownEvent && _canSend && !_sending && !widget.busy) {
        unawaited(_pasteFromClipboard());
      }
      return KeyEventResult.handled;
    }
    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter || keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (_input.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    _send();
    return KeyEventResult.handled;
  }

  /// 正文里的图片交给全屏浏览；浏览列表取当前频道所有图片，翻页才能连续。
  void _openImage(String url, {int? channelId}) {
    final items = mediaItemsInMessages(widget.messages);
    final index = items.indexWhere(
      (item) => item.url == url && item.channelId == channelId,
    );
    if (index < 0) {
      showMediaViewer(
        context,
        urls: [url],
        items: [MediaImageItem(url: url, channelId: channelId)],
      );
      return;
    }
    showMediaViewer(
      context,
      urls: items.map((item) => item.url).toList(growable: false),
      items: items,
      initialIndex: index,
    );
  }
}

class _ChatPaneState extends _ChatPaneStateBase with _ChatComposerMixin {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final horizontal = context.isCompact ? 16.0 : 32.0;
    final welcomeTitle = switch (widget.scope) {
      ChatScope.channel => l10n.chatWelcomeTitle(widget.channelName),
      ChatScope.server => l10n.chatServerTitle,
      ChatScope.direct => _recipientName ?? l10n.chatScopeDirect,
    };
    final welcomeBody = widget.scope == ChatScope.channel
        ? widget.description
        : '';

    return Focus(
      focusNode: _selectionFocus,
      onKeyEvent: _handleSelectionKeyEvent,
      child: Stack(
        children: [
          Positioned.fill(
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                // 富文本、图片与惰性列表布局都可能修正底部的实际位置。
                if (notification.depth == 0 &&
                    _followingMessages &&
                    _scroll.hasClients &&
                    _scroll.position.userScrollDirection ==
                        ScrollDirection.idle) {
                  _scheduleScrollToEnd();
                }
                return false;
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0) {
                    if (notification is UserScrollNotification &&
                        notification.direction != ScrollDirection.idle) {
                      _scrollRequest++;
                      _scrollingToEnd = false;
                    }
                    if (notification is ScrollUpdateNotification &&
                        !_scrollingToEnd) {
                      _followingMessages =
                          notification.metrics.extentAfter < 72;
                    }
                  }
                  return false;
                },
                child: SelectionArea(
                  onSelectionChanged: (content) {
                    _dragSelection = content?.plainText ?? '';
                  },
                  child: SelectionContainer(
                    delegate: _chatSelectionDelegate,
                    child: ValueListenableBuilder<double>(
                      valueListenable: _dockInset,
                      builder: (context, dockInset, _) => PrismListView(
                        controller: _scroll,
                        // 拖动消息列表时收起键盘，避免触屏上键盘挡住输入区。
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          24,
                          horizontal,
                          24 + dockInset,
                        ),
                        estimatedItemExtent: 84,
                        itemCount: widget.messages.length + 1,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: _contentMaxWidth,
                                ),
                                child: _Welcome(
                                  title: welcomeTitle,
                                  body: welcomeBody,
                                ),
                              ),
                            );
                          }
                          final message = widget.messages[index - 1];
                          final animateEntry = identical(
                            message,
                            _animatedMessage,
                          );
                          final isSelected =
                              _selecting && _selectedMessages.contains(message);
                          return Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: _contentMaxWidth,
                              ),
                              child: MemoBuilder(
                                inputs: [
                                  message,
                                  animateEntry,
                                  context.isCompact,
                                  _selecting,
                                  isSelected,
                                  _canSend,
                                ],
                                builder: (context) => _MessageRow(
                                  avatar: widget.avatarBuilder?.call(message),
                                  message: message,
                                  onImageTap: (url) => _openImage(
                                    url,
                                    channelId:
                                        message.scope == ChatScope.channel &&
                                            message.targetId > 0
                                        ? message.targetId
                                        : null,
                                  ),
                                  animateEntry: animateEntry,
                                  selecting: _selecting,
                                  selected: isSelected,
                                  selectionDelegate: _chatSelectionDelegate,
                                  onCopy: () => unawaited(
                                    _dragSelection.isNotEmpty
                                        ? _copyText(_dragSelection)
                                        : _copyMessages([message]),
                                  ),
                                  onQuote: _canSend
                                      ? () => _quoteMessage(message)
                                      : null,
                                  onStartSelect: () =>
                                      _enterSelectionMode(message),
                                  onToggleSelect: () =>
                                      _toggleMessageSelection(message),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_selecting)
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _input,
                    builder: (context, value, _) =>
                        _buildSlashCommandAutocomplete(context, value.text),
                  ),
                _MeasureDockHeight(
                  onHeightChanged: _handleDockHeightChanged,
                  child: _selecting
                      ? _buildSelectionBar(context, l10n)
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 没有当前投递目标时保留范围选择入口，禁止发送。
                            if (_image != null)
                              _buildImagePreview(context, l10n),
                            _buildTypingIndicator(context, l10n),
                            context.isCompact
                                ? _CompactWorkspaceBottomBar(
                                    key: _compactBottomBarKey,
                                    input: _input,
                                    focusNode: _focus,
                                    canSend: _canSend,
                                    sending: _sending,
                                    uploadingImage: _uploadingImage,
                                    uploadProgress: _uploadProgress,
                                    busy: widget.busy,
                                    hasImage: _image != null,
                                    hintText: _composerHintText(context, l10n),
                                    scope: widget.scope,
                                    onScopeChanged: widget.onScopeChanged,
                                    recipients: widget.recipients,
                                    onRecipientChanged:
                                        widget.onRecipientChanged,
                                    onRecipientSelected:
                                        widget.onRecipientSelected,
                                    selectedRecipient: _selectedRecipient,
                                    unreadScopes: widget.unreadScopes,
                                    unreadPeers: widget.unreadPeers,
                                    onSend: _send,
                                    onKeyEvent: _handleKeyEvent,
                                    onPickImage: widget.onPickImage == null
                                        ? null
                                        : () =>
                                              _selectImage(widget.onPickImage!),
                                  )
                                : _buildComposer(context, l10n),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
