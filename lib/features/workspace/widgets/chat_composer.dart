part of 'chat_pane.dart';

mixin _ChatComposerMixin on _ChatPaneStateBase {
  Widget _buildTypingIndicator(BuildContext context, AppLocalizations l10n) {
    final typingName = _activeTypingDisplayName();
    final horizontal = context.isCompact ? 20.0 : 40.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final Widget child = typingName == null
        ? const SizedBox.shrink(key: ValueKey('typing-none'))
        : Padding(
            key: ValueKey('typing-$typingName'),
            padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 6),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    l10n.chatTyping(typingName),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodySmall?.copyWith(
                      color: context.scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          );
    if (reduceMotion) {
      return child;
    }
    return AnimatedSwitcher(
      duration: Motion.effectsFast,
      switchInCurve: Motion.effectsFastCurve,
      switchOutCurve: Motion.effectsFastCurve.flipped,
      child: child,
    );
  }

  Widget _buildSelectionBar(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final texts = context.texts;
    final horizontal = context.isCompact ? 16.0 : 32.0;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottom = context.isCompact ? math.max(16.0, safeBottom) : 24.0;
    final count = _selectedMessages.length;

    return Padding(
      padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, bottom),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
          child: _buildFloatingContainer(
            context,
            glassStyle: glassPillStyleOf(context),
            fallbackColor: scheme.surfaceContainerHigh,
            shadows: dockShadowsOf(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('chat-selection-cancel'),
                    onPressed: _exitSelectionMode,
                    icon: Icon(
                      Icons.close_rounded,
                      size: IconSizes.toolbar,
                      semanticLabel: l10n.commonCancel,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.chatSelectedCount(count),
                      key: const ValueKey('chat-selected-count'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: texts.titleSmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('chat-selected-copy'),
                    onPressed: count == 0
                        ? null
                        : () => unawaited(_copySelectedMessages()),
                    child: Text(l10n.commonCopy),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingContainer(
    BuildContext context, {
    required LiquidGlassStyle glassStyle,
    required Color fallbackColor,
    required List<BoxShadow> shadows,
    bool clip = false,
    bool omitOutline = false,
    required Widget child,
  }) {
    final scheme = context.scheme;
    final content = clip
        ? ClipRSuperellipse(borderRadius: AppRadius.xl, child: child)
        : child;
    if (LiquidGlassScope.of(context)) {
      return LiquidGlass(
        style: glassStyle,
        borderRadius: AppRadius.xl,
        shadows: shadows,
        child: content,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fallbackColor,
        shape: omitOutline
            ? AppShape.xl
            : AppShape.xl.copyWith(side: BorderSide(color: scheme.outline)),
        shadows: shadows,
      ),
      child: content,
    );
  }

  Widget _buildImagePreview(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final horizontal = context.isCompact ? 16.0 : 32.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
          child: TextFieldTapRegion(
            child: _buildFloatingContainer(
              context,
              glassStyle: glassPillStyleOf(context),
              fallbackColor: scheme.surfaceContainerHigh,
              shadows: dockShadowsOf(context),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    ClipRSuperellipse(
                      borderRadius: AppRadius.md,
                      child: Image.memory(
                        _image!.bytes,
                        width: 64,
                        height: 64,
                        fit: BoxFit.cover,
                        cacheWidth:
                            (64 * MediaQuery.devicePixelRatioOf(context))
                                .round()
                                .clamp(1, 256),
                        errorBuilder: (context, error, stack) =>
                            const SizedBox.square(
                              dimension: 64,
                              child: Icon(Icons.broken_image_rounded),
                            ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _image!.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      onPressed: _sending
                          ? null
                          : () {
                              setState(() {
                                _image = null;
                                _uploadedImageUrl = null;
                              });
                              _syncComposerAuraMode();
                            },
                      icon: Icon(
                        Icons.close_rounded,
                        semanticLabel: l10n.chatRemoveImage,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAutocompletePanel(BuildContext context, TextEditingValue value) {
    final ac = _currentAutocomplete(value);
    if (ac == null || ac.items.isEmpty) {
      return const SizedBox.shrink();
    }

    final scheme = context.scheme;
    final horizontal = context.isCompact ? 16.0 : 32.0;
    final maxHeight = math.min(220.0, ac.items.length * 44.0 + 8.0);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontal),
      child: Center(
        child: TextFieldTapRegion(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: _contentMaxWidth,
              maxHeight: maxHeight + 8.0,
            ),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _buildFloatingContainer(
                context,
                glassStyle: glassMenuStyleOf(context),
                fallbackColor: scheme.surfaceContainerHighest,
                shadows: menuShadowsOf(context),
                clip: true,
                child: SurfaceScope(
                  level: floatingSurfaceLevelFor(scheme),
                  child: PrismListView(
                    controller: _autocompleteScroll,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemExtent: 44,
                    itemCount: ac.items.length,
                    itemBuilder: (context, index) {
                      final item = ac.items[index];
                      return ValueListenableBuilder<int>(
                        valueListenable: _autocompleteSelectedIndex,
                        builder: (context, selectedIndex, _) {
                          final active =
                              index ==
                              selectedIndex.clamp(0, ac.items.length - 1);
                          final labelColor = active
                              ? scheme.onPrimaryContainer
                              : scheme.primary;
                          final secondaryColor = active
                              ? scheme.onPrimaryContainer
                              : scheme.onSurfaceVariant;
                          return DecoratedBox(
                            decoration: ShapeDecoration(
                              color: active
                                  ? scheme.primaryContainer
                                  : Colors.transparent,
                              shape: AppShape.sm,
                            ),
                            child: AnimatedInkWell(
                              customBorder: AppShape.sm,
                              onTap: () =>
                                  _applyAutocompleteSelection(ac, index),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                child: Row(
                                  children: [
                                    if (item.isAi) ...[
                                      const AiClientBadge(size: 14),
                                      const SizedBox(width: 6),
                                    ],
                                    Text(
                                      item.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: context.texts.labelLarge?.copyWith(
                                        color: labelColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (item.args.isNotEmpty) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        item.args,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: context.texts.bodySmall
                                            ?.copyWith(
                                              color: active
                                                  ? scheme.onPrimaryContainer
                                                  : scheme.tertiary,
                                            ),
                                      ),
                                    ],
                                    if (item.description.isNotEmpty) ...[
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          item.description,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.texts.bodySmall
                                              ?.copyWith(color: secondaryColor),
                                        ),
                                      ),
                                    ] else
                                      const Spacer(),
                                    if (ac.kind ==
                                            ChatAutocompleteKind.command &&
                                        widget.scope == ChatScope.channel &&
                                        item.secondaryLabel.isNotEmpty) ...[
                                      const SizedBox(width: 8),
                                      Text(
                                        item.secondaryLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: context.texts.labelSmall
                                            ?.copyWith(color: secondaryColor),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _composerHintText(BuildContext context, AppLocalizations l10n) {
    final target = switch (widget.scope) {
      ChatScope.server => l10n.chatScopeServer,
      ChatScope.channel => widget.channelName,
      ChatScope.direct =>
        _selectedRecipient?.nickname ?? l10n.chatRecipientUnavailable,
    };
    return l10n.chatComposerHintTo(target);
  }

  Widget _buildComposer(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final texts = context.texts;
    final horizontal = context.isCompact ? 16.0 : 32.0;
    final bottom = context.isCompact ? 16.0 : 24.0;
    final scope = widget.scope;

    final useGlass = LiquidGlassScope.of(context);
    final composerSurface = _buildFloatingContainer(
      context,
      glassStyle: glassPillStyleOf(context),
      // 暗色主面板本身就是 surfaceContainer，输入条往上一级
      // （Highest）才浮得出来；亮色维持原状。
      fallbackColor: scheme.surfaceContainerHigh,
      shadows: dockShadowsOf(context),
      omitOutline: true,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _ScopeButton(
              scope: scope,
              onChanged: widget.onScopeChanged,
              recipients: widget.recipients,
              onRecipientChanged: widget.onRecipientChanged,
              onRecipientSelected: widget.onRecipientSelected,
              selectedRecipient: _selectedRecipient,
              unreadScopes: widget.unreadScopes,
              unreadPeers: widget.unreadPeers,
              enabled: !_sending && !widget.busy,
            ),
            if (widget.onPickImage != null)
              IconButton(
                onPressed: !_sending && !widget.busy
                    ? () => _selectImage(widget.onPickImage!)
                    : null,
                icon: Icon(
                  Icons.add_photo_alternate_outlined,
                  size: IconSizes.toolbar,
                  semanticLabel: l10n.chatAttachImage,
                ),
              ),
            const SizedBox(width: 4),
            Expanded(
              child: WidthBuilder(
                builder: (context, width) {
                  final hintStyle = texts.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  );
                  var hintText = _composerHintText(context, l10n);
                  if (scope == ChatScope.channel) {
                    final textWidth = math.max(0.0, width - 44);
                    final painter = TextPainter(
                      text: TextSpan(text: hintText, style: hintStyle),
                      maxLines: 1,
                      textDirection: Directionality.of(context),
                      textScaler: MediaQuery.textScalerOf(context),
                    )..layout(maxWidth: textWidth);
                    final overflows = painter.didExceedMaxLines;
                    painter.dispose();
                    if (overflows) {
                      hintText = l10n.chatComposerHintTo(l10n.chatScopeChannel);
                    }
                  }
                  return Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _handleKeyEvent,
                    child: Semantics(
                      label: hintText,
                      child: TextField(
                        key: const ValueKey('chat-composer-field'),
                        controller: _input,
                        focusNode: _focus,
                        enabled: _canSend,
                        minLines: 1,
                        maxLines: 5,
                        keyboardType: TextInputType.multiline,
                        // 触屏没有 Tab 键：点输入框外收起键盘。
                        onTapOutside: (_) =>
                            FocusManager.instance.primaryFocus?.unfocus(),
                        style: texts.bodyMedium?.copyWith(
                          color: scheme.onSurface,
                        ),
                        decoration: InputDecoration(
                          hintText: hintText,
                          hintMaxLines: 1,
                          hintStyle: hintStyle,
                          filled: false,
                          hoverColor: Colors.transparent,
                          isDense: true,
                          border: const NoInputBorder(),
                          enabledBorder: const NoInputBorder(),
                          focusedBorder: const NoInputBorder(),
                          disabledBorder: const NoInputBorder(),
                          errorBorder: const NoInputBorder(),
                          focusedErrorBorder: const NoInputBorder(),
                          // 文本距弧边的总内边距 = 容器 8 + 22 = 30，
                          // 与有效圆角半径（60 高钳制后的 30）光学对齐。
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 22,
                            vertical: 11,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 4),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _input,
              builder: (context, value, child) {
                final sendButton = IconButton(
                  onPressed:
                      !widget.busy &&
                          !_sending &&
                          _canSend &&
                          (value.text.trim().isNotEmpty || _image != null)
                      ? _send
                      : null,
                  style: ButtonStyle.from(foregroundColor: scheme.primary),
                  icon: Icon(
                    Icons.send_rounded,
                    size: IconSizes.toolbar,
                    semanticLabel: l10n.chatSend,
                  ),
                );
                return _uploadingImage
                    ? ProgressRing(
                        progress: _uploadProgress,
                        size: 40,
                        strokeWidth: 2.5,
                        color: scheme.primary,
                        child: sendButton,
                      )
                    : sendButton;
              },
            ),
          ],
        ),
      ),
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, bottom),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
          child: TextFieldTapRegion(
            child: ValueListenableBuilder<AiComposerAuraMode>(
              valueListenable: _composerAuraMode,
              child: composerSurface,
              builder: (context, auraMode, child) => AiComposerAura(
                key: const ValueKey('chat-composer-ai-aura'),
                mode: auraMode,
                borderRadius: AppRadius.xl,
                restingBorderColor: useGlass ? null : scheme.outline,
                child: child!,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

typedef _DraftTarget = ({
  ChatScope scope,
  String? uid,
  int? clientId,
  int? channelId,
  String channelFallback,
});

class _ComposerDraft {
  const _ComposerDraft({
    this.value = TextEditingValue.empty,
    this.image,
    this.uploadedUrl,
  });
  final TextEditingValue value;
  final PickedChatImage? image;
  final String? uploadedUrl;
}

class _ScopeButton extends StatelessWidget {
  const _ScopeButton({
    required this.scope,
    required this.onChanged,
    required this.recipients,
    required this.onRecipientChanged,
    required this.enabled,
    required this.unreadScopes,
    required this.unreadPeers,
    this.selectedRecipient,
    this.onRecipientSelected,
  });

  final ChatScope scope;
  final ValueChanged<ChatScope> onChanged;
  final List<ClientView> recipients;
  final ValueChanged<String> onRecipientChanged;
  final ValueChanged<ClientView>? onRecipientSelected;
  final ClientView? selectedRecipient;
  final bool enabled;
  final Set<ChatScope> unreadScopes;
  final Set<String> unreadPeers;

  bool get _hasUnread => unreadScopes.isNotEmpty || unreadPeers.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final isDirect = scope == ChatScope.direct;
    return IconButton(
      onPressed: !enabled
          ? null
          : () {
              final navigator = Navigator.of(context, rootNavigator: true);
              final capturedThemes = InheritedTheme.capture(
                from: context,
                to: navigator.context,
              );
              navigator.push<void>(
                SnapSheetRoute<void>(
                  fitsContent: true,
                  sheetBarrierColor: scheme.scrim.withValues(alpha: 0.32),
                  barrierLabel: MaterialLocalizations.of(context)
                      .modalBarrierDismissLabel,
                  builder: (context, _) => capturedThemes.wrap(
                    SurfaceScope(
                      level: SurfaceLevel.page,
                      child: Material(
                        type: MaterialType.transparency,
                        child: SafeArea(
                          top: false,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: MediaQuery.sizeOf(context).height * .7,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SheetDragHandle(),
                                const SizedBox(height: 8),
                                Flexible(
                                  child: ListView(
                                    shrinkWrap: true,
                                    children: [
                                      for (final entry in [
                                        (
                                          ChatScope.channel,
                                          l10n.chatScopeChannel,
                                          Icons.chat_bubble_rounded,
                                        ),
                                        (
                                          ChatScope.server,
                                          l10n.chatScopeServer,
                                          Icons.public_rounded,
                                        ),
                                      ])
                                        _ScopeOptionRow(
                                          icon: entry.$3,
                                          title: entry.$2,
                                          unread: unreadScopes.contains(
                                            entry.$1,
                                          ),
                                          selected: scope == entry.$1,
                                          onTap: () {
                                            Navigator.pop(context);
                                            onChanged(entry.$1);
                                          },
                                        ),
                                      if (recipients.isNotEmpty) ...[
                                        Divider(
                                          color: dividerColorOf(context),
                                          height: 1,
                                        ),
                                        ExpansionTile(
                                          leading: const Icon(
                                            Icons.person_rounded,
                                          ),
                                          title: Row(
                                            children: [
                                              Text(l10n.chatScopeDirect),
                                              if (unreadPeers.isNotEmpty) ...[
                                                const SizedBox(width: 8),
                                                const _UnreadDot(),
                                              ],
                                            ],
                                          ),
                                          initiallyExpanded: false,
                                          shape: const Border(),
                                          collapsedShape: const Border(),
                                          textColor: isDirect
                                              ? scheme.primary
                                              : null,
                                          iconColor: isDirect
                                              ? scheme.primary
                                              : null,
                                          collapsedTextColor: isDirect
                                              ? scheme.primary
                                              : null,
                                          collapsedIconColor: isDirect
                                              ? scheme.primary
                                              : null,
                                          children: [
                                            for (final peer in recipients)
                                              _ScopeOptionRow(
                                                icon: Icons.person_rounded,
                                                title: peer.nickname,
                                                subtitle: l10n.chatDirectTag,
                                                unread: unreadPeers.contains(
                                                  peer.uid,
                                                ),
                                                selected:
                                                    isDirect &&
                                                    peer.uid ==
                                                        selectedRecipient?.uid,
                                                onTap: () {
                                                  Navigator.pop(context);
                                                  if (onRecipientSelected !=
                                                      null) {
                                                    onRecipientSelected!(peer);
                                                  } else {
                                                    onRecipientChanged(
                                                      peer.uid,
                                                    );
                                                  }
                                                },
                                              ),
                                          ],
                                        ),
                                      ],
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
                ),
              );
            },
      icon: Badge(
        isLabelVisible: _hasUnread,
        smallSize: 8,
        backgroundColor: scheme.error,
        child: Icon(
          switch (scope) {
            ChatScope.server => Icons.public_rounded,
            ChatScope.channel => Icons.chat_bubble_rounded,
            ChatScope.direct => Icons.person_rounded,
          },
          size: IconSizes.toolbar,
          semanticLabel: _hasUnread
              ? l10n.chatScopeUnread
              : l10n.chatScopeTitle,
        ),
      ),
    );
  }
}

class _ScopeOptionRow extends StatelessWidget {
  const _ScopeOptionRow({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.unread,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool unread;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final foreground = selected ? scheme.onPrimaryContainer : null;
    final semanticLabel = [
      title,
      if (subtitle != null && subtitle!.isNotEmpty) subtitle!,
      if (unread) l10n.chatUnread,
    ].join(', ');
    final row = DecoratedBox(
      decoration: ShapeDecoration(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        shape: AppShape.none,
      ),
      child: AnimatedInkWell(
        onTap: onTap,
        selected: selected,
        child: ListRow(
          leading: Icon(icon, color: foreground),
          title: Text(
            title,
            style: foreground != null ? TextStyle(color: foreground) : null,
          ),
          subtitle: subtitle == null ? null : Text(subtitle!),
          trailing: unread ? const _UnreadDot() : null,
        ),
      ),
    );
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      selected: selected,
      enabled: true,
      label: semanticLabel,
      onTap: onTap,
      child: ExcludeSemantics(child: row),
    );
  }
}

/// 未读提示的小圆点；随行文字一起读出，不额外占用文案。
class _UnreadDot extends StatelessWidget {
  const _UnreadDot();

  @override
  Widget build(BuildContext context) {
    return Icon(
      Icons.circle,
      size: 8,
      color: context.scheme.error,
      semanticLabel: AppLocalizations.of(context).chatUnread,
    );
  }
}
