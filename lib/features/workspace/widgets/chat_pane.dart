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
        SelectionArea,
        Switch,
        TextButton,
        TextField;
import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, defaultTargetPlatform;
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
import '../../../widgets/ai_aura.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart' hide Divider;
import '../../../widgets/progress_ring.dart';
import 'media_viewer.dart';
import 'message_content.dart';

import 'chat_autocomplete.dart';
import 'chat_format.dart';
import 'chat_image_stack.dart';
import 'chat_search.dart';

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
    this.hasMoreHistory = false,
    this.loadingOlderHistory = false,
    this.onLoadOlderHistory,
    this.searchOpen = false,
    this.onSearchOpenChanged,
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
  final bool hasMoreHistory;
  final bool loadingOlderHistory;
  final VoidCallback? onLoadOlderHistory;
  final bool searchOpen;
  final ValueChanged<bool>? onSearchOpenChanged;

  @override
  State<ChatPane> createState() => _ChatPaneState();
}

const _contentMaxWidth = Sizes.chatContent;

abstract class _ChatPaneStateBase extends State<ChatPane> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _selectionFocus = FocusNode();
  final _scroll = ScrollController();
  final _listController = ListController();
  final _dockInset = ValueNotifier<double>(90);
  final _scrollPillState = ValueNotifier<({bool visible, int unreadCount})>((
    visible: false,
    unreadCount: 0,
  ));
  final _autocompleteSelectedIndex = ValueNotifier<int>(0);
  final _dismissedAutocompleteToken = ValueNotifier<String?>(null);
  final _composerAuraMode = ValueNotifier<AiComposerAuraMode>(
    AiComposerAuraMode.off,
  );
  final _autocompleteScroll = ScrollController();
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  bool _searchOpen = false;
  String _searchQuery = '';
  List<int> _searchMatches = const <int>[];
  Set<int> _searchMatchSet = const <int>{};
  int _searchCursor = 0;
  List<ChatMessage>? _searchCachedMessages;
  String _searchCachedQuery = '';
  bool _loadOlderDispatched = false;
  String? _lastAutocompleteToken;
  final _chatSelectionDelegate = _ChatSelectionDelegate();
  final _compactBottomBarKey = GlobalKey<_CompactWorkspaceBottomBarState>();
  int _scrollRequest = 0;
  bool _followingMessages = true;
  bool _scrollingToEnd = false;
  ChatMessage? _animatedMessage;

  bool _selecting = false;
  final Set<ChatMessage> _selectedMessages = <ChatMessage>{};
  final Set<ChatMessage> _expandedStackMessages = <ChatMessage>{};
  final Set<ChatMessage> _pinnedStackCards = <ChatMessage>{};
  List<ChatMessage>? _displayCachedMessages;
  bool _displayCachedSelecting = false;
  int _expandedStateVersion = 0;
  int _displayCachedExpandedVersion = -1;
  ChatDisplayProjection _displayProjection =
      const ChatDisplayProjection.empty();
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
        _syncComposerAuraMode();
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
    _focus.addListener(_syncComposerAuraMode);
    _recipientName = _selectedRecipient?.nickname;
    _searchOpen = widget.searchOpen;
    _syncComposerAuraMode();
    if (widget.messages.isEmpty &&
        widget.hasMoreHistory &&
        !widget.loadingOlderHistory &&
        widget.onLoadOlderHistory != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.messages.isEmpty &&
            widget.hasMoreHistory &&
            !widget.loadingOlderHistory) {
          widget.onLoadOlderHistory?.call();
        }
      });
    }
    _scheduleScrollToEnd();
  }

  void _handleInputChanged() {
    if (_restoringDraft) return;
    widget.onDraftChanged?.call(_input.value);
    final currentText = _input.text;
    final rawAc = _resolveRawAutocomplete(_input.value);
    if (rawAc?.token != _lastAutocompleteToken) {
      _lastAutocompleteToken = rawAc?.token;
      _autocompleteSelectedIndex.value = 0;
      if (_dismissedAutocompleteToken.value != null &&
          _dismissedAutocompleteToken.value != rawAc?.token) {
        _dismissedAutocompleteToken.value = null;
      }
    }
    final textChanged = currentText != _lastObservedText;
    _lastObservedText = currentText;
    _syncComposerAuraMode();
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

  List<ClientView> get _channelTsClawClients {
    if (widget.scope != ChatScope.channel ||
        !widget.canSendChannel ||
        widget.selfChannelId == null) {
      return const [];
    }
    return widget.recipients
        .where(
          (peer) =>
              peer.channelId == widget.selfChannelId &&
              peer.id != widget.selfClientId &&
              isTsClawClient(peer),
        )
        .toList(growable: false);
  }

  bool get _isSelectedRecipientTyping {
    if (widget.scope != ChatScope.direct || widget.typingPeers.isEmpty) {
      return false;
    }
    final selected = _selectedRecipient;
    if (selected == null) {
      return false;
    }
    for (final peer in widget.typingPeers) {
      if (peer.clientId == selected.id) {
        return true;
      }
    }
    return false;
  }

  void _syncComposerAuraMode() {
    _composerAuraMode.value = resolveAiComposerAuraMode(
      scope: widget.scope,
      canSend: _canSend,
      text: _input.text,
      hasFocus: _focus.hasFocus,
      hasAttachment: _image != null,
      selectedRecipient: _selectedRecipient,
      isSelectedRecipientTyping: _isSelectedRecipientTyping,
      channelTsClawClients: _channelTsClawClients,
    );
  }

  ChatAutocompleteState? _resolveRawAutocomplete(TextEditingValue value) {
    if (_selecting || !_canSend) {
      return null;
    }
    return resolveChatAutocomplete(
      value,
      commandBots: _commandBots,
      prefixFor: _commandPrefixFor,
      recipients: widget.recipients,
      activeChannelId: widget.channelId ?? widget.selfChannelId,
      aiTriggerBots: _channelTsClawClients,
    );
  }

  ChatAutocompleteState? _currentAutocomplete(TextEditingValue value) {
    final ac = _resolveRawAutocomplete(value);
    if (ac == null || ac.token == _dismissedAutocompleteToken.value) {
      return null;
    }
    return ac;
  }

  void _applyAutocompleteSelection(ChatAutocompleteState ac, [int? index]) {
    final selected = index ?? _autocompleteSelectedIndex.value;
    final nextValue = applyChatAutocomplete(_input.value, ac, selected);
    _dismissedAutocompleteToken.value = null;
    _lastAutocompleteToken = null;
    _autocompleteSelectedIndex.value = 0;
    _input.value = nextValue;
    _focus.requestFocus();
  }

  void _scrollAutocompleteToIndex(int index) {
    if (!_autocompleteScroll.hasClients) {
      return;
    }
    const rowHeight = 44.0;
    final top = index * rowHeight;
    final bottom = top + rowHeight;
    final position = _autocompleteScroll.position;
    if (top < position.pixels) {
      _autocompleteScroll.jumpTo(top.clamp(0.0, position.maxScrollExtent));
    } else if (bottom > position.pixels + position.viewportDimension) {
      final target = bottom - position.viewportDimension;
      _autocompleteScroll.jumpTo(target.clamp(0.0, position.maxScrollExtent));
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
    if (widget.searchOpen != oldWidget.searchOpen &&
        widget.searchOpen != _searchOpen) {
      _setSearchOpen(widget.searchOpen, notifyParent: false);
    }
    if (widget.loadingOlderHistory != oldWidget.loadingOlderHistory &&
        !widget.loadingOlderHistory) {
      _loadOlderDispatched = false;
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
      _expandedStackMessages.clear();
      _pinnedStackCards.clear();
      _expandedStateVersion++;
      _dragSelection = '';
      _lastAutocompleteToken = null;
      _dismissedAutocompleteToken.value = null;
      _autocompleteSelectedIndex.value = 0;
      _scrollPillState.value = (visible: false, unreadCount: 0);
      _loadOlderDispatched = false;
      if (_searchOpen || _searchQuery.isNotEmpty) {
        _setSearchOpen(false);
      }
    } else if (_selectedMessages.isNotEmpty ||
        _expandedStackMessages.isNotEmpty ||
        _pinnedStackCards.isNotEmpty) {
      final visible = widget.messages.toSet();
      _selectedMessages.removeWhere((m) => !visible.contains(m));
      if (_expandedStackMessages.isNotEmpty) {
        final before = _expandedStackMessages.length;
        _expandedStackMessages.removeWhere((m) => !visible.contains(m));
        if (_expandedStackMessages.length != before) {
          _expandedStateVersion++;
        }
      }
      _pinnedStackCards.removeWhere((m) => !visible.contains(m));
    }
    if (changed &&
        widget.messages.isEmpty &&
        widget.hasMoreHistory &&
        !widget.loadingOlderHistory &&
        widget.onLoadOlderHistory != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.messages.isEmpty &&
            widget.hasMoreHistory &&
            !widget.loadingOlderHistory) {
          widget.onLoadOlderHistory?.call();
        }
      });
    }
    final isHeadPrepend =
        !changed &&
        oldWidget.messages.isNotEmpty &&
        widget.messages.length > oldWidget.messages.length &&
        identical(widget.messages.lastOrNull, oldWidget.messages.lastOrNull) &&
        !identical(widget.messages.firstOrNull, oldWidget.messages.firstOrNull);
    if (isHeadPrepend) {
      _loadOlderDispatched = false;
      final anchorIdx = widget.messages.indexWhere(
        (m) => identical(m, oldWidget.messages.first),
      );
      final resolvedMsgIdx =
          (anchorIdx >= 0
                  ? anchorIdx
                  : (widget.messages.length - oldWidget.messages.length))
              .clamp(0, widget.messages.length - 1);
      final projection = _ensureDisplayProjection();
      final targetDisplayIdx = projection.messageToDisplayIndex[resolvedMsgIdx];
      _followingMessages = false;
      _scrollRequest++;
      _scrollingToEnd = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) {
          return;
        }
        _listController.jumpToItem(
          index: targetDisplayIdx + 1,
          scrollController: _scroll,
          alignment: 0.0,
        );
      });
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
    if (changed ||
        (!isHeadPrepend && newMessage && (following || latest.fromSelf))) {
      _scheduleScrollToEnd();
    } else if (!changed &&
        !isHeadPrepend &&
        newMessage &&
        !following &&
        !latest.fromSelf) {
      final oldTail = oldWidget.messages.lastOrNull;
      final oldTailIdx = oldTail == null
          ? -1
          : widget.messages.lastIndexWhere((m) => identical(m, oldTail));
      final appended = oldTailIdx >= 0
          ? (widget.messages.length - 1 - oldTailIdx)
          : 1;
      if (appended > 0) {
        final prev = _scrollPillState.value;
        _scrollPillState.value = (
          visible: true,
          unreadCount: prev.unreadCount + appended,
        );
      }
    }
    if (_searchOpen && _searchQuery.isNotEmpty) {
      _recomputeSearchMatches(preserveAnchor: oldWidget.messages);
    }
    _syncComposerAuraMode();
  }

  @override
  void dispose() {
    _notifyDirectChatClosedIfRecent();
    _input.removeListener(_handleInputChanged);
    _focus.removeListener(_syncComposerAuraMode);
    _input.dispose();
    _focus.dispose();
    _selectionFocus.dispose();
    _scroll.dispose();
    _listController.dispose();
    _dockInset.dispose();
    _scrollPillState.dispose();
    _autocompleteSelectedIndex.dispose();
    _dismissedAutocompleteToken.dispose();
    _composerAuraMode.dispose();
    _autocompleteScroll.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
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

  bool _isPrimaryShortcut(KeyEvent event, LogicalKeyboardKey key) {
    final keyboard = HardwareKeyboard.instance;
    final isApple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    return event.logicalKey == key &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed &&
        (isApple
            ? keyboard.isMetaPressed && !keyboard.isControlPressed
            : keyboard.isControlPressed && !keyboard.isMetaPressed);
  }

  void _setSearchOpen(bool open, {bool notifyParent = true}) {
    if (_searchOpen == open && !open && _searchQuery.isEmpty) {
      return;
    }
    setState(() {
      _searchOpen = open;
      if (!open) {
        _searchController.clear();
        _searchQuery = '';
        _searchMatches = const <int>[];
        _searchMatchSet = const <int>{};
        _searchCursor = 0;
        _searchCachedMessages = null;
        _searchCachedQuery = '';
      }
    });
    if (notifyParent) {
      widget.onSearchOpenChanged?.call(open);
    }
    if (open) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchOpen) {
          _searchFocus.requestFocus();
        }
      });
    } else if (_canSend) {
      _focus.requestFocus();
    }
  }

  void _recomputeSearchMatches({List<ChatMessage>? preserveAnchor}) {
    final query = _searchQuery;
    final matches =
        identical(widget.messages, _searchCachedMessages) &&
            query == _searchCachedQuery
        ? _searchMatches
        : findChatSearchMatches(widget.messages, query);
    _searchCachedMessages = widget.messages;
    _searchCachedQuery = query;
    int nextCursor = 0;
    if (preserveAnchor != null &&
        _searchMatches.isNotEmpty &&
        _searchCursor < _searchMatches.length) {
      final oldIdx = _searchMatches[_searchCursor];
      if (oldIdx >= 0 && oldIdx < preserveAnchor.length) {
        final anchorMsg = preserveAnchor[oldIdx];
        final found = matches.indexWhere(
          (i) => identical(widget.messages[i], anchorMsg),
        );
        if (found >= 0) {
          nextCursor = found;
        }
      }
    }
    _searchMatches = matches;
    _searchMatchSet = matches.isEmpty ? const <int>{} : matches.toSet();
    _searchCursor = matches.isEmpty
        ? 0
        : nextCursor.clamp(0, matches.length - 1);
  }

  ChatDisplayProjection _ensureDisplayProjection() {
    if (identical(_displayCachedMessages, widget.messages) &&
        _displayCachedSelecting == _selecting &&
        _displayCachedExpandedVersion == _expandedStateVersion) {
      return _displayProjection;
    }
    _displayCachedMessages = widget.messages;
    _displayCachedSelecting = _selecting;
    _displayCachedExpandedVersion = _expandedStateVersion;
    _displayProjection = projectChatDisplayItems(
      widget.messages,
      expandAll: _selecting,
      expandedStackMessages: _expandedStackMessages,
    );
    return _displayProjection;
  }

  void _expandImageStack(List<ImageStackEntry> entries) {
    setState(() {
      for (final entry in entries) {
        _expandedStackMessages.add(entry.message);
      }
      _expandedStateVersion++;
    });
  }

  void _collapseImageStack(List<ImageStackEntry> entries) {
    setState(() {
      for (final entry in entries) {
        _expandedStackMessages.remove(entry.message);
      }
      _expandedStateVersion++;
    });
  }

  void _pinStackActiveIndex(ImageStackDisplayItem item, int nextIndex) {
    final clamped = nextIndex.clamp(0, item.entries.length - 1);
    setState(() {
      _pinStackCardUnchecked(item, item.entries[clamped].message);
    });
  }

  bool _pinStackCardUnchecked(ImageStackDisplayItem item, ChatMessage target) {
    final isTail = identical(target, item.entries.last.message);
    var changed = false;
    for (final entry in item.entries) {
      if (_pinnedStackCards.remove(entry.message)) {
        changed = true;
      }
    }
    if (!isTail) {
      if (_pinnedStackCards.add(target)) {
        changed = true;
      }
    }
    return changed;
  }

  void _syncSearchMatchStackCard() {
    if (_searchMatches.isEmpty) {
      return;
    }
    final msgIdx = _searchMatches[_searchCursor];
    final projection = _ensureDisplayProjection();
    if (msgIdx < 0 || msgIdx >= projection.messageToDisplayIndex.length) {
      return;
    }
    final displayItem =
        projection.items[projection.messageToDisplayIndex[msgIdx]];
    if (displayItem is ImageStackDisplayItem) {
      _pinStackCardUnchecked(displayItem, widget.messages[msgIdx]);
    }
  }

  void _handleSearchChanged(String raw) {
    setState(() {
      _searchQuery = raw;
      _recomputeSearchMatches();
      _syncSearchMatchStackCard();
    });
    if (_searchMatches.isNotEmpty) {
      _jumpToActiveSearchMatch();
    }
  }

  void _stepSearch({required bool previous}) {
    if (_searchMatches.isEmpty) {
      return;
    }
    setState(() {
      _searchCursor = stepChatSearchCursor(
        current: _searchCursor,
        total: _searchMatches.length,
        previous: previous,
      );
      _syncSearchMatchStackCard();
    });
    _jumpToActiveSearchMatch();
  }

  void _jumpToActiveSearchMatch() {
    if (_searchMatches.isEmpty) {
      return;
    }
    final messageIndex = _searchMatches[_searchCursor];
    final projection = _ensureDisplayProjection();
    if (messageIndex < 0 ||
        messageIndex >= projection.messageToDisplayIndex.length) {
      return;
    }
    final targetIndex = projection.messageToDisplayIndex[messageIndex] + 1;
    _followingMessages = false;
    _scrollRequest++;
    _scrollingToEnd = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) {
        return;
      }
      _listController.jumpToItem(
        index: targetIndex,
        scrollController: _scroll,
        alignment: 0.3,
      );
    });
  }

  KeyEventResult _handleSearchFieldKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _setSearchOpen(false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleSelectionKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (_isPrimaryShortcut(event, LogicalKeyboardKey.keyF)) {
      _setSearchOpen(true);
      return KeyEventResult.handled;
    }
    if (!_selecting) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _exitSelectionMode();
      return KeyEventResult.handled;
    }
    if (_isPrimaryShortcut(event, LogicalKeyboardKey.keyC) &&
        _selectedMessages.isNotEmpty) {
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
    if (_scrollPillState.value.visible ||
        _scrollPillState.value.unreadCount != 0) {
      _scrollPillState.value = (visible: false, unreadCount: 0);
    }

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
    _syncComposerAuraMode();

    void restoreDraft() {
      if (!mounted) return;
      if (destination == _target(widget)) {
        if (_input.text.isEmpty && _image == null) {
          _input.value = draft;
          setState(() {
            _image = image;
            _uploadedImageUrl = uploadedUrl;
          });
          _syncComposerAuraMode();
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
        _syncComposerAuraMode();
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
    if (_isPrimaryShortcut(event, LogicalKeyboardKey.keyF)) {
      if (event is KeyDownEvent) {
        _setSearchOpen(true);
      }
      return KeyEventResult.handled;
    }
    final keyboard = HardwareKeyboard.instance;
    final isPasteShortcut =
        widget.onPasteImage != null &&
        _isPrimaryShortcut(event, LogicalKeyboardKey.keyV);
    if (isPasteShortcut) {
      if (event is KeyDownEvent && _canSend && !_sending && !widget.busy) {
        unawaited(_pasteFromClipboard());
      }
      return KeyEventResult.handled;
    }
    final ac = _currentAutocomplete(_input.value);
    if (ac != null && ac.items.isNotEmpty) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.arrowDown) {
        final next = (_autocompleteSelectedIndex.value + 1) % ac.items.length;
        _autocompleteSelectedIndex.value = next;
        _scrollAutocompleteToIndex(next);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        final next =
            (_autocompleteSelectedIndex.value - 1 + ac.items.length) %
            ac.items.length;
        _autocompleteSelectedIndex.value = next;
        _scrollAutocompleteToIndex(next);
        return KeyEventResult.handled;
      }
      final isPlainTab =
          key == LogicalKeyboardKey.tab &&
          !keyboard.isShiftPressed &&
          !keyboard.isAltPressed &&
          !keyboard.isControlPressed &&
          !keyboard.isMetaPressed;
      final isPlainEnter =
          (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter) &&
          !keyboard.isShiftPressed &&
          !keyboard.isAltPressed &&
          !keyboard.isControlPressed &&
          !keyboard.isMetaPressed;
      if (isPlainTab || isPlainEnter) {
        _applyAutocompleteSelection(ac);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        _dismissedAutocompleteToken.value = ac.token;
        return KeyEventResult.handled;
      }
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
  void _openImage(String url, {int? channelId, int? messageIndex}) {
    final items = <MediaImageItem>[];
    int? matchedIndex;
    for (var i = 0; i < widget.messages.length; i++) {
      final message = widget.messages[i];
      final pinnedChannelId = pinnedChannelIdForMessage(message);
      for (final line in message.text.split('\n')) {
        final parsed = parseImageUrl(line, pinnedChannelId: pinnedChannelId);
        if (parsed != null) {
          if (matchedIndex == null &&
              parsed == url &&
              pinnedChannelId == channelId &&
              (messageIndex == null || messageIndex == i)) {
            matchedIndex = items.length;
          }
          items.add(MediaImageItem(url: parsed, channelId: pinnedChannelId));
        }
      }
    }
    final index =
        matchedIndex ??
        items.indexWhere(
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

  void _saveImage(MediaImageItem item) {
    unawaited(saveMediaImage(context, item));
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

    final displayItems = _ensureDisplayProjection().items;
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
                      final metrics = notification.metrics;
                      _followingMessages = metrics.extentAfter < 72;
                      final prevPill = _scrollPillState.value;
                      if (_followingMessages) {
                        if (prevPill.visible || prevPill.unreadCount != 0) {
                          _scrollPillState.value = (
                            visible: false,
                            unreadCount: 0,
                          );
                        }
                      } else if (metrics.extentAfter >= 160 &&
                          !prevPill.visible) {
                        _scrollPillState.value = (
                          visible: true,
                          unreadCount: prevPill.unreadCount,
                        );
                      }
                      if (metrics.pixels <= 160 &&
                          metrics.maxScrollExtent > 0 &&
                          widget.hasMoreHistory &&
                          !widget.loadingOlderHistory &&
                          !_loadOlderDispatched &&
                          widget.onLoadOlderHistory != null) {
                        _loadOlderDispatched = true;
                        widget.onLoadOlderHistory!.call();
                      }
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
                        listController: _listController,
                        // 拖动消息列表时收起键盘，避免触屏上键盘挡住输入区。
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          _searchOpen ? 76 : 24,
                          horizontal,
                          24 + dockInset,
                        ),
                        estimatedItemExtent: 84,
                        itemCount: displayItems.length + 1,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: _contentMaxWidth,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (widget.loadingOlderHistory)
                                      const Padding(
                                        padding: EdgeInsets.only(bottom: 12),
                                        child: Center(
                                          child: ActivityIndicator(size: 18),
                                        ),
                                      ),
                                    _Welcome(
                                      title: welcomeTitle,
                                      body: welcomeBody,
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }
                          final displayItem = displayItems[index - 1];
                          switch (displayItem) {
                            case SingleChatDisplayItem(
                              :final messageIndex,
                              :final message,
                              :final collapseStackEntries,
                            ):
                              final animateEntry = identical(
                                message,
                                _animatedMessage,
                              );
                              final isSelected =
                                  _selecting &&
                                  _selectedMessages.contains(message);
                              final rowIsMatch =
                                  _searchOpen &&
                                  _searchMatchSet.contains(messageIndex);
                              final rowHighlightQuery = rowIsMatch
                                  ? _searchQuery
                                  : '';
                              final rowIsActiveMatch =
                                  rowIsMatch &&
                                  _searchMatches.isNotEmpty &&
                                  _searchMatches[_searchCursor] == messageIndex;
                              final canCollapse =
                                  collapseStackEntries != null && !_selecting;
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
                                      rowHighlightQuery,
                                      rowIsActiveMatch,
                                      canCollapse,
                                    ],
                                    builder: (context) => _MessageRow(
                                      avatar: widget.avatarBuilder?.call(
                                        message,
                                      ),
                                      message: message,
                                      highlightQuery: rowHighlightQuery,
                                      activeHighlight: rowIsActiveMatch,
                                      onImageTap: (url) => _openImage(
                                        url,
                                        channelId: pinnedChannelIdForMessage(
                                          message,
                                        ),
                                        messageIndex: messageIndex,
                                      ),
                                      onSaveImage: _saveImage,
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
                                      collapseStackKey: canCollapse
                                          ? ValueKey(
                                              'image-stack-collapse-${collapseStackEntries.first.messageIndex}',
                                            )
                                          : null,
                                      onCollapseStack: canCollapse
                                          ? () => _collapseImageStack(
                                              collapseStackEntries,
                                            )
                                          : null,
                                    ),
                                  ),
                                ),
                              );
                            case ImageStackDisplayItem(:final entries):
                              final activeIndex = displayItem
                                  .resolveActiveIndex(_pinnedStackCards);
                              final activeEntry = entries[activeIndex];
                              final activeMessage = activeEntry.message;
                              final animateEntry = entries.any(
                                (entry) =>
                                    identical(entry.message, _animatedMessage),
                              );
                              final rowIsMatch =
                                  _searchOpen &&
                                  entries.any(
                                    (entry) => _searchMatchSet.contains(
                                      entry.messageIndex,
                                    ),
                                  );
                              final rowHighlightQuery = rowIsMatch
                                  ? _searchQuery
                                  : '';
                              final rowIsActiveMatch =
                                  rowIsMatch &&
                                  _searchMatches.isNotEmpty &&
                                  displayItem.containsMessageIndex(
                                    _searchMatches[_searchCursor],
                                  );
                              final prevUrl = activeIndex > 0
                                  ? entries[activeIndex - 1].url
                                  : null;
                              final nextUrl = activeIndex + 1 < entries.length
                                  ? entries[activeIndex + 1].url
                                  : null;
                              return Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: _contentMaxWidth,
                                  ),
                                  child: MemoBuilder(
                                    inputs: [
                                      entries.first.message,
                                      entries.length,
                                      activeIndex,
                                      activeMessage,
                                      prevUrl,
                                      nextUrl,
                                      animateEntry,
                                      context.isCompact,
                                      _canSend,
                                      rowHighlightQuery,
                                      rowIsActiveMatch,
                                    ],
                                    builder: (context) => _ImageStackRow(
                                      avatar: widget.avatarBuilder?.call(
                                        activeMessage,
                                      ),
                                      entries: entries,
                                      activeIndex: activeIndex,
                                      onActiveIndexChanged: (next) =>
                                          _pinStackActiveIndex(
                                            displayItem,
                                            next,
                                          ),
                                      onOpenImage: (entry) => _openImage(
                                        entry.url,
                                        channelId: entry.channelId,
                                        messageIndex: entry.messageIndex,
                                      ),
                                      onExpand: () =>
                                          _expandImageStack(entries),
                                      onSaveImage: _saveImage,
                                      onCopy: () => unawaited(
                                        _copyMessages([activeMessage]),
                                      ),
                                      onQuote: _canSend
                                          ? () => _quoteMessage(activeMessage)
                                          : null,
                                      onStartSelect: () =>
                                          _enterSelectionMode(activeMessage),
                                      highlightQuery: rowHighlightQuery,
                                      activeHighlight: rowIsActiveMatch,
                                      animateEntry: animateEntry,
                                    ),
                                  ),
                                ),
                              );
                          }
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_searchOpen)
            Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 0),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
                  child: _buildFloatingContainer(
                    context,
                    glassStyle: glassPillStyleOf(context),
                    fallbackColor: context.scheme.surfaceContainerHigh,
                    shadows: menuShadowsOf(context),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Focus(
                              canRequestFocus: false,
                              skipTraversal: true,
                              onKeyEvent: _handleSearchFieldKeyEvent,
                              child: SearchField(
                                key: const ValueKey('chat-search-field'),
                                controller: _searchController,
                                focusNode: _searchFocus,
                                hintText: l10n.chatSearchHint,
                                height: 36,
                                fill: Colors.transparent,
                                onChanged: _handleSearchChanged,
                                onSubmitted: () => _stepSearch(
                                  previous:
                                      HardwareKeyboard.instance.isShiftPressed,
                                ),
                              ),
                            ),
                          ),
                          if (_searchQuery.trim().isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Text(
                                l10n.chatSearchMatchCount(
                                  _searchMatches.isEmpty
                                      ? 0
                                      : _searchCursor + 1,
                                  _searchMatches.length,
                                ),
                                key: const ValueKey('chat-search-match-count'),
                                style: context.texts.labelSmall?.copyWith(
                                  color: context.scheme.onSurfaceVariant,
                                  fontFeatures: tabularFigures,
                                ),
                              ),
                            ),
                          if (widget.hasMoreHistory &&
                              !widget.loadingOlderHistory)
                            TextButton(
                              key: const ValueKey('chat-load-older'),
                              onPressed: widget.onLoadOlderHistory,
                              child: Text(l10n.chatLoadOlder),
                            ),
                          const SizedBox(width: 4),
                          SurfaceScope(
                            level: SurfaceLevel.block,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TonalButtonGroup(
                                  size: TonalButtonSize.compact,
                                  children: [
                                    IconButton(
                                      key: const ValueKey(
                                        'chat-search-previous',
                                      ),
                                      onPressed: _searchMatches.isEmpty
                                          ? null
                                          : () => _stepSearch(previous: true),
                                      icon: Icon(
                                        Icons.keyboard_arrow_up_rounded,
                                        size: IconSizes.toolbar,
                                        semanticLabel: l10n.chatSearchPrevious,
                                      ),
                                    ),
                                    IconButton(
                                      key: const ValueKey('chat-search-next'),
                                      onPressed: _searchMatches.isEmpty
                                          ? null
                                          : () => _stepSearch(previous: false),
                                      icon: Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                        size: IconSizes.toolbar,
                                        semanticLabel: l10n.chatSearchNext,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(width: 6),
                                TonalButtonTheme(
                                  size: TonalButtonSize.compact,
                                  child: ElasticPress(
                                    child: IconButton(
                                      key: const ValueKey('chat-search-close'),
                                      onPressed: () => _setSearchOpen(false),
                                      icon: Icon(
                                        Icons.close_rounded,
                                        size: IconSizes.toolbar,
                                        semanticLabel: l10n.commonCancel,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!_selecting)
            Align(
              alignment: Alignment.bottomRight,
              child: ValueListenableBuilder<double>(
                valueListenable: _dockInset,
                builder: (context, dockInset, _) =>
                    ValueListenableBuilder<({bool visible, int unreadCount})>(
                      valueListenable: _scrollPillState,
                      builder: (context, pill, _) {
                        if (!pill.visible) {
                          return const SizedBox.shrink();
                        }
                        final scheme = context.scheme;
                        final label = pill.unreadCount > 0
                            ? l10n.chatUnreadBelow(
                                pill.unreadCount > 99
                                    ? '99+'
                                    : '${pill.unreadCount}',
                              )
                            : l10n.chatBackToBottom;
                        return Padding(
                          padding: EdgeInsets.fromLTRB(
                            horizontal,
                            0,
                            horizontal,
                            dockInset + 10,
                          ),
                          child: _buildFloatingContainer(
                            context,
                            glassStyle: glassPillStyleOf(context),
                            fallbackColor: pill.unreadCount > 0
                                ? scheme.primaryContainer
                                : scheme.surfaceContainerHigh,
                            shadows: menuShadowsOf(context),
                            clip: true,
                            child: AnimatedInkWell(
                              key: const ValueKey('chat-scroll-pill'),
                              customBorder: AppShape.xl,
                              onTap: () {
                                _scrollPillState.value = (
                                  visible: false,
                                  unreadCount: 0,
                                );
                                _scheduleScrollToEnd();
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.arrow_downward_rounded,
                                      size: IconSizes.small + 2,
                                      color: pill.unreadCount > 0
                                          ? scheme.onPrimaryContainer
                                          : scheme.onSurface,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      label,
                                      key: const ValueKey(
                                        'chat-scroll-pill-label',
                                      ),
                                      maxLines: 1,
                                      style: context.texts.labelMedium
                                          ?.copyWith(
                                            color: pill.unreadCount > 0
                                                ? scheme.onPrimaryContainer
                                                : scheme.onSurface,
                                            fontFeatures: tabularFigures,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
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
                  ValueListenableBuilder<String?>(
                    valueListenable: _dismissedAutocompleteToken,
                    builder: (context, _, _) =>
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _input,
                          builder: (context, value, _) =>
                              _buildAutocompletePanel(context, value),
                        ),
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
                                    composerAuraMode: _composerAuraMode,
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
