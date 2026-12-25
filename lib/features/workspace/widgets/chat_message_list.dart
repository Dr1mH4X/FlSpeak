part of 'chat_pane.dart';

class _Welcome extends StatelessWidget {
  const _Welcome({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final texts = context.texts;

    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: texts.headlineSmall?.copyWith(
                fontSize: 24,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (body.isNotEmpty) ...[
              const SizedBox(height: 4),
              MessageContent(
                text: body,
                selectable: false,
                onImageSave: (url) => unawaited(
                  saveMediaImage(context, MediaImageItem(url: url)),
                ),
                style:
                    texts.bodyMedium?.copyWith(
                      fontSize: 14,
                      color: scheme.onSurfaceVariant,
                    ) ??
                    const TextStyle(),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ChatSelectionDelegate extends StaticSelectionContainerDelegate {
  final Map<Selectable, _MessageSelectionRegistrar> _registrars =
      <Selectable, _MessageSelectionRegistrar>{};

  void addMessageSelectable(
    Selectable selectable,
    _MessageSelectionRegistrar registrar,
  ) {
    _registrars[selectable] = registrar;
    add(selectable);
  }

  void removeMessageSelectable(Selectable selectable) {
    _registrars.remove(selectable);
    remove(selectable);
  }

  @override
  SelectedContent? getSelectedContent() {
    final entries = <({ChatMessage? message, String text})>[];
    final messageSelections = <({ChatMessage message, String text})>[];
    for (final selectable in selectables) {
      final data = selectable.getSelectedContent();
      if (data == null || data.plainText.isEmpty) continue;
      final message = _registrars[selectable]?.message;
      entries.add((message: message, text: data.plainText));
      if (message != null && data.plainText.trim().isNotEmpty) {
        messageSelections.add((message: message, text: data.plainText));
      }
    }
    if (entries.isEmpty) {
      return null;
    }
    if (messageSelections.length < 2) {
      final buffer = StringBuffer();
      for (final entry in entries) {
        buffer.write(entry.text);
      }
      return SelectedContent(plainText: buffer.toString());
    }
    final formatted = formatChatSelectionForCopy(messageSelections);
    final leading = [
      for (final entry in entries)
        if (entry.message == null) entry.text,
    ];
    if (leading.isEmpty) {
      return SelectedContent(plainText: formatted);
    }
    return SelectedContent(plainText: '${leading.join()}\n$formatted');
  }

  @override
  void dispose() {
    _registrars.clear();
    super.dispose();
  }
}

class _MessageSelectionRegistrar implements SelectionRegistrar {
  _MessageSelectionRegistrar(this._delegate, this.message);

  final _ChatSelectionDelegate _delegate;
  ChatMessage message;

  @override
  void add(Selectable selectable) {
    _delegate.addMessageSelectable(selectable, this);
  }

  @override
  void remove(Selectable selectable) {
    _delegate.removeMessageSelectable(selectable);
  }
}

class _MessageSelectionBoundary extends StatefulWidget {
  const _MessageSelectionBoundary({
    required this.message,
    required this.chatDelegate,
    required this.child,
  });

  final ChatMessage message;
  final _ChatSelectionDelegate chatDelegate;
  final Widget child;

  @override
  State<_MessageSelectionBoundary> createState() =>
      _MessageSelectionBoundaryState();
}

class _MessageSelectionBoundaryState extends State<_MessageSelectionBoundary> {
  final _delegate = StaticSelectionContainerDelegate();
  late _MessageSelectionRegistrar _registrar = _MessageSelectionRegistrar(
    widget.chatDelegate,
    widget.message,
  );

  @override
  void didUpdateWidget(_MessageSelectionBoundary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatDelegate != widget.chatDelegate) {
      _registrar = _MessageSelectionRegistrar(
        widget.chatDelegate,
        widget.message,
      );
    } else {
      _registrar.message = widget.message;
    }
  }

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SelectionContainer(
      registrar: _registrar,
      delegate: _delegate,
      child: widget.child,
    );
  }
}

class _MessageHeader extends StatelessWidget {
  const _MessageHeader({
    required this.message,
    required this.highlightQuery,
    required this.activeHighlight,
  });

  final ChatMessage message;
  final String highlightQuery;
  final bool activeHighlight;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final texts = context.texts;
    return SelectionContainer.disabled(
      child: Row(
        children: [
          Flexible(
            child: highlightQuery.trim().isEmpty
                ? Text(
                    message.from,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: texts.labelLarge?.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                : Text.rich(
                    TextSpan(
                      children: buildHighlightTextSpans(
                        message.from,
                        highlightQuery,
                        baseStyle: texts.labelLarge?.copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                        highlightStyle:
                            (texts.labelLarge?.copyWith(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ) ??
                                    const TextStyle())
                                .copyWith(
                                  backgroundColor: activeHighlight
                                      ? scheme.primary
                                      : scheme.tertiaryContainer,
                                  color: activeHighlight
                                      ? scheme.onPrimary
                                      : scheme.onTertiaryContainer,
                                ),
                      ),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
          const SizedBox(width: 8),
          Text(
            clockTime(message.at),
            style: texts.labelSmall?.copyWith(
              fontSize: 12,
              color: scheme.onSurfaceVariant,
              fontFeatures: tabularFigures,
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageRow extends StatelessWidget {
  const _MessageRow({
    this.avatar,
    required this.message,
    required this.onImageTap,
    this.onSaveImage,
    this.highlightQuery = '',
    this.activeHighlight = false,
    this.animateEntry = false,
    this.selecting = false,
    this.selected = false,
    this.selectionDelegate,
    this.onCopy,
    this.onQuote,
    this.onStartSelect,
    this.onToggleSelect,
    this.collapseStackKey,
    this.onCollapseStack,
  });

  final ChatMessage message;
  final Widget? avatar;
  final ValueChanged<String> onImageTap;
  final ValueChanged<MediaImageItem>? onSaveImage;
  final String highlightQuery;
  final bool activeHighlight;
  final bool animateEntry;
  final bool selecting;
  final bool selected;
  final _ChatSelectionDelegate? selectionDelegate;
  final VoidCallback? onCopy;
  final VoidCallback? onQuote;
  final VoidCallback? onStartSelect;
  final VoidCallback? onToggleSelect;
  final Key? collapseStackKey;
  final VoidCallback? onCollapseStack;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;
    final pinnedChannelId = pinnedChannelIdForMessage(message);
    final standaloneImageUrl = standaloneImageUrlForMessage(message);
    final messageMenuItems = <PopupMenuItem>[
      PopupMenuItem(label: l10n.commonCopy, onPressed: onCopy),
      if (onQuote != null)
        PopupMenuItem(label: l10n.chatQuote, onPressed: onQuote),
      PopupMenuItem(label: l10n.chatSelectMessages, onPressed: onStartSelect),
    ];
    final rowMenuItems = <PopupMenuItem>[
      if (standaloneImageUrl != null && onSaveImage != null)
        PopupMenuItem(
          label: l10n.commonSave,
          onPressed: () => onSaveImage!(
            MediaImageItem(url: standaloneImageUrl, channelId: pinnedChannelId),
          ),
        ),
      ...messageMenuItems,
    ];

    Widget bodyContent = MessageContent(
      text: message.text,
      channelId: pinnedChannelId,
      selectable: false,
      highlightQuery: highlightQuery,
      activeHighlight: activeHighlight,
      style:
          texts.bodyMedium?.copyWith(color: scheme.onSurface, height: 1.5) ??
          const TextStyle(),
      onImageTap: selecting ? null : onImageTap,
      onImageSave:
          !selecting && standaloneImageUrl == null && onSaveImage != null
          ? (url) => onSaveImage!(
              MediaImageItem(url: url, channelId: pinnedChannelId),
            )
          : null,
      extraImageMenuItems: messageMenuItems,
    );

    if (onCollapseStack != null && !selecting) {
      bodyContent = Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          bodyContent,
          SelectionContainer.disabled(
            child: TonalButton(
              key: collapseStackKey,
              size: TonalButtonSize.compact,
              label: l10n.chatImageStackCollapse,
              onPressed: onCollapseStack,
            ),
          ),
        ],
      );
    }

    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (selecting) ...[
          SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.only(top: 6, right: 8),
              child: Checkbox(
                value: selected,
                onChanged: (_) => onToggleSelect?.call(),
              ),
            ),
          ),
        ],
        SelectionContainer.disabled(
          child:
              avatar ??
              ClientAvatar(nickname: message.from, size: AvatarSize.medium),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _MessageHeader(
                message: message,
                highlightQuery: highlightQuery,
                activeHighlight: activeHighlight,
              ),
              const SizedBox(height: 2),
              if (!selecting && selectionDelegate != null)
                _MessageSelectionBoundary(
                  message: message,
                  chatDelegate: selectionDelegate!,
                  child: bodyContent,
                )
              else
                bodyContent,
            ],
          ),
        ),
      ],
    );

    final Widget row;
    if (selecting) {
      row = Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: SelectionContainer.disabled(
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: selected
                  ? scheme.primaryContainer.withValues(alpha: 0.35)
                  : Colors.transparent,
              shape: AppShape.md,
            ),
            child: AnimatedInkWell(
              customBorder: AppShape.md,
              onTap: onToggleSelect,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: content,
              ),
            ),
          ),
        ),
      );
    } else {
      row = Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: activeHighlight
                ? scheme.primaryContainer.withValues(alpha: 0.22)
                : Colors.transparent,
            shape: AppShape.md,
          ),
          child: ContextMenuRegion(menuItems: rowMenuItems, child: content),
        ),
      );
    }

    if (!animateEntry || MediaQuery.disableAnimationsOf(context)) {
      return row;
    }
    return _AnimatedMessageEntry(child: row);
  }
}

class _ImageStackRow extends StatelessWidget {
  const _ImageStackRow({
    this.avatar,
    required this.entries,
    required this.activeIndex,
    required this.onActiveIndexChanged,
    required this.onOpenImage,
    required this.onExpand,
    required this.onSaveImage,
    required this.onCopy,
    this.onQuote,
    required this.onStartSelect,
    this.highlightQuery = '',
    this.activeHighlight = false,
    this.animateEntry = false,
  });

  final Widget? avatar;
  final List<ImageStackEntry> entries;
  final int activeIndex;
  final ValueChanged<int> onActiveIndexChanged;
  final ValueChanged<ImageStackEntry> onOpenImage;
  final VoidCallback onExpand;
  final ValueChanged<MediaImageItem> onSaveImage;
  final VoidCallback onCopy;
  final VoidCallback? onQuote;
  final VoidCallback onStartSelect;
  final String highlightQuery;
  final bool activeHighlight;
  final bool animateEntry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final clampedIndex = activeIndex.clamp(0, entries.length - 1);
    final activeEntry = entries[clampedIndex];
    final activeMessage = activeEntry.message;

    final content = SelectionContainer.disabled(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          avatar ??
              ClientAvatar(
                nickname: activeMessage.from,
                size: AvatarSize.medium,
              ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _MessageHeader(
                  message: activeMessage,
                  highlightQuery: highlightQuery,
                  activeHighlight: activeHighlight,
                ),
                const SizedBox(height: 2),
                ChatImageStackDeck(
                  entries: entries,
                  activeIndex: clampedIndex,
                  onActiveIndexChanged: onActiveIndexChanged,
                  onOpenImage: onOpenImage,
                  onExpand: onExpand,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final row = Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: activeHighlight
              ? scheme.primaryContainer.withValues(alpha: 0.22)
              : Colors.transparent,
          shape: AppShape.md,
        ),
        child: ContextMenuRegion(
          menuItems: [
            PopupMenuItem(
              label: l10n.commonSave,
              onPressed: () => onSaveImage(
                MediaImageItem(
                  url: activeEntry.url,
                  channelId: activeEntry.channelId,
                ),
              ),
            ),
            PopupMenuItem(label: l10n.commonCopy, onPressed: onCopy),
            if (onQuote != null)
              PopupMenuItem(label: l10n.chatQuote, onPressed: onQuote),
            PopupMenuItem(
              label: l10n.chatSelectMessages,
              onPressed: onStartSelect,
            ),
          ],
          child: content,
        ),
      ),
    );

    if (!animateEntry || MediaQuery.disableAnimationsOf(context)) {
      return row;
    }
    return _AnimatedMessageEntry(child: row);
  }
}

class _AnimatedMessageEntry extends StatefulWidget {
  const _AnimatedMessageEntry({required this.child});

  final Widget child;

  @override
  State<_AnimatedMessageEntry> createState() => _AnimatedMessageEntryState();
}

class _AnimatedMessageEntryState extends State<_AnimatedMessageEntry>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: Motion.spatialFast,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: Motion.spatialCurve,
  );

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.08),
          end: Offset.zero,
        ).animate(_curve),
        child: widget.child,
      ),
    );
  }
}

class _MeasureDockHeight extends SingleChildRenderObjectWidget {
  const _MeasureDockHeight({
    required this.onHeightChanged,
    required super.child,
  });

  final ValueChanged<double> onHeightChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureDockHeight(onHeightChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasureDockHeight renderObject,
  ) {
    renderObject.onHeightChanged = onHeightChanged;
  }
}

class _RenderMeasureDockHeight extends RenderProxyBox {
  _RenderMeasureDockHeight(this.onHeightChanged);

  ValueChanged<double> onHeightChanged;
  double? _lastHeight;
  bool _scheduled = false;

  @override
  void detach() {
    _scheduled = false;
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (_lastHeight != null && (height - _lastHeight!).abs() <= 0.5) {
      return;
    }
    _lastHeight = height;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!attached) return;
      final current = _lastHeight;
      if (current != null) {
        onHeightChanged(current);
      }
    });
  }
}
