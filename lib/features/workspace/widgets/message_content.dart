import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide PopupMenuItem;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../../../core/image_host.dart';
import '../../../core/models.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/prism.dart'
    show AppShape, ContextMenuRegion, PopupMenuItem;
import '../../../widgets/remote_image.dart';

/// TS6 官方客户端发图时使用的消息结构。
///
/// 注意：这不是 URL。图片字节在 myTeamSpeak 的附件服务里，`file_id` 只是
/// 官方客户端的引用；没有 myTS 账号/媒体服务时无法下载。
class Ts6Attachment {
  const Ts6Attachment({
    required this.fileId,
    required this.chatUserId,
    required this.fileName,
    required this.fileSize,
    required this.body,
  });

  final String fileId;
  final String chatUserId;
  final String fileName;
  final int fileSize;
  final String body;
}

/// 只解析官方客户端的 `ts.file.myts` JSON；普通文本返回 null。
Ts6Attachment? parseTs6Attachment(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith('{') || !trimmed.contains('"msg_type"')) {
    return null;
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    if (decoded['msg_type'] != 'ts.file.myts') {
      return null;
    }
    final fileId = _string(decoded['file_id']);
    final fileName = _string(decoded['file_name']);
    if (fileId.isEmpty || fileName.isEmpty) {
      return null;
    }
    return Ts6Attachment(
      fileId: fileId,
      chatUserId: _string(decoded['chat_user_id']),
      fileName: fileName,
      fileSize: _int(decoded['file_size']),
      body: _string(decoded['body']),
    );
  } on FormatException {
    return null;
  }
}

/// 从一条消息里提取显式的图片 URL。
///
/// 支持 TS6 Markdown 图片、TS3 风格 `[img]...[/img]`，以及整行裸图片 URL。
/// `tsfile://` 仅在 [pinnedChannelId] 非空且与引用频道一致时放行，避免跨频道抓取。
/// 普通链接不会触发抓取，避免把每条消息都变成网络请求。
String? parseImageUrl(String raw, {int? pinnedChannelId}) {
  final text = raw.trim();
  if (text.isEmpty) {
    return null;
  }
  final markdown = RegExp(r'^!\[[^\]]*\]\(\s*<?(\S+?)>?(?:\s+"[^"]*")?\s*\)$')
      .firstMatch(text);
  if (markdown != null) {
    return _allowedImageUrl(
      markdown.group(1)!,
      pinnedChannelId: pinnedChannelId,
    );
  }
  final bbcode = RegExp(
    r'^\[img\](.+?)\[/img\]$',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(text);
  if (bbcode != null) {
    return _allowedImageUrl(
      bbcode.group(1)!.trim(),
      pinnedChannelId: pinnedChannelId,
    );
  }
  final selfLink = _selfTitledHttpImageUrl(text);
  if (selfLink != null) {
    return selfLink;
  }
  if (!text.contains('\n')) {
    final url = _httpImageUrl(text);
    if (url != null && _looksLikeImagePath(url)) {
      return url;
    }
  }
  return null;
}

String? _selfTitledHttpImageUrl(String text) {
  final match = RegExp(r'^\[([^\]]+)\]\(\s*<?(\S+?)>?\s*\)$').firstMatch(text);
  if (match == null) {
    return null;
  }
  final label = match.group(1)!.trim();
  final href = match.group(2)!.trim();
  if (label != href) {
    return null;
  }
  final url = _httpImageUrl(href);
  if (url != null && _looksLikeImagePath(url)) {
    return url;
  }
  return null;
}

String _promoteStandaloneImageLines(String text) {
  if (!text.contains('\n')) {
    return text;
  }
  final lines = text.split('\n');
  final out = <String>[];
  String? activeFence;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();
    final fenceMatch = RegExp(r'^(`{3,}|~{3,})').firstMatch(trimmed);
    if (fenceMatch != null) {
      final marker = fenceMatch.group(1)!;
      if (activeFence == null) {
        activeFence = marker[0] * marker.length;
      } else if (marker[0] == activeFence[0] &&
          marker.length >= activeFence.length) {
        activeFence = null;
      }
      out.add(line);
      continue;
    }
    if (activeFence == null) {
      final bare = _httpImageUrl(trimmed);
      final promoted =
          _selfTitledHttpImageUrl(trimmed) ??
          (bare != null && _looksLikeImagePath(bare) ? bare : null);
      if (promoted != null) {
        // 前后空行保证图片独立成段，避免软换行将其并入相邻文本。
        if (out.isNotEmpty && out.last.trim().isNotEmpty) {
          out.add('');
        }
        out.add('![](<$promoted>)');
        if (i + 1 < lines.length && lines[i + 1].trim().isNotEmpty) {
          out.add('');
        }
        continue;
      }
    }
    out.add(line);
  }
  return out.join('\n');
}

String? _allowedImageUrl(String raw, {int? pinnedChannelId}) {
  final httpUrl = _httpImageUrl(raw);
  if (httpUrl != null) {
    return httpUrl;
  }
  if (pinnedChannelId == null) {
    return null;
  }
  final tsRef = parseTsFileImageRef(raw);
  if (tsRef != null && tsRef.channelId == pinnedChannelId) {
    return raw.trim();
  }
  return null;
}

String? _httpImageUrl(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri.toString();
}

bool _looksLikeImagePath(String url) {
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
  return RegExp(r'\.(?:png|jpe?g|gif|webp|avif)$').hasMatch(path);
}

String _string(Object? value) => value is String ? value : '';

int _int(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? 0;
  }
  return 0;
}

/// 在系统默认浏览器中打开消息里的 http/https 链接。
Future<bool> openMessageUrl(String url) async {
  if (kIsWeb) {
    return false;
  }
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return false;
  }
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Exception {
    return false;
  }
}

/// 渲染消息与频道内容：纯标准 Markdown + TS6 官方附件占位。
///
/// 前端解耦：不处理任何 BBCode 转换，只接收由 Rust 后端归一化后的标准 Markdown。
/// 将纯文本中大小写无关匹配的关键词拆分为普通与高亮 `TextSpan`。
List<InlineSpan> buildHighlightTextSpans(
  String text,
  String query, {
  required TextStyle? baseStyle,
  required TextStyle highlightStyle,
}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty || text.isEmpty) {
    return [TextSpan(text: text, style: baseStyle)];
  }
  final pattern = RegExp(RegExp.escape(trimmed), caseSensitive: false);
  final spans = <InlineSpan>[];
  var cursor = 0;
  for (final match in pattern.allMatches(text)) {
    if (match.start > cursor) {
      spans.add(
        TextSpan(text: text.substring(cursor, match.start), style: baseStyle),
      );
    }
    spans.add(TextSpan(text: match.group(0), style: highlightStyle));
    cursor = match.end;
  }
  if (cursor < text.length) {
    spans.add(TextSpan(text: text.substring(cursor), style: baseStyle));
  }
  return spans;
}

class MessageContent extends StatefulWidget {
  const MessageContent({
    required this.text,
    required this.style,
    this.channelId,
    this.selectable = true,
    this.onImageTap,
    this.onImageSave,
    this.extraImageMenuItems = const <PopupMenuItem>[],
    this.onLinkTap,
    this.highlightQuery = '',
    this.activeHighlight = false,
    super.key,
  });

  final String text;
  final TextStyle style;
  final String highlightQuery;
  final bool activeHighlight;

  /// 消息所属频道 ID；仅频道聊天传入，用于钉死 `tsfile://` 不可跨频道读取。
  final int? channelId;

  /// 独立使用时默认开启 `SelectableText`；处于外层 `SelectionArea` 内时关闭以支持跨消息连续拖选。
  final bool selectable;

  /// 点击正文图片时把 URL 交给上层（例如打开全屏浏览）。
  final ValueChanged<String>? onImageTap;

  /// 右键/长按正文图片触发保存时的回调；为 null 时不在图片内部嵌套菜单。
  final ValueChanged<String>? onImageSave;

  /// 内联图片菜单中附加在「保存图片」之后的消息级操作项。
  final List<PopupMenuItem> extraImageMenuItems;

  /// 点击正文链接时的回调；未传入时调用系统默认浏览器打开。
  final ValueChanged<String>? onLinkTap;

  @override
  State<MessageContent> createState() => _MessageContentState();
}

class _MessageContentState extends State<MessageContent> {
  final List<TapGestureRecognizer> _recognizers = [];
  md.Document? _lastParsedDocument;

  @override
  void didUpdateWidget(covariant MessageContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text && widget.text.isEmpty) {
      _disposeRecognizers();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _handleMarkdownParseStart(md.Document document) {
    if (identical(_lastParsedDocument, document)) {
      return;
    }
    _lastParsedDocument = document;
    _disposeRecognizers();
  }

  void _disposeRecognizers() {
    if (_recognizers.isEmpty) {
      return;
    }
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  void _handleLinkTap(String href) {
    final trimmed = href.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final onLinkTap = widget.onLinkTap;
    if (onLinkTap != null) {
      onLinkTap(trimmed);
      return;
    }
    unawaited(openMessageUrl(trimmed));
  }

  GestureRecognizer? _createLinkRecognizer(String? href) {
    final trimmed = href?.trim() ?? '';
    if (trimmed.isEmpty) {
      return null;
    }
    final recognizer = TapGestureRecognizer()
      ..onTap = () => _handleLinkTap(trimmed);
    _recognizers.add(recognizer);
    return recognizer;
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final style = widget.style;
    final attachment = parseTs6Attachment(text);
    if (attachment != null) {
      _lastParsedDocument = null;
      _disposeRecognizers();
      return _AttachmentCard(attachment: attachment, style: style);
    }

    final standaloneImage = parseImageUrl(
      text,
      pinnedChannelId: widget.channelId,
    );
    if (standaloneImage != null) {
      _lastParsedDocument = null;
      _disposeRecognizers();
      return _UrlImage(
        url: standaloneImage,
        channelId: widget.channelId,
        onTap: widget.onImageTap,
        onSave: widget.onImageSave,
        extraMenuItems: widget.extraImageMenuItems,
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final codeBackgroundColor = scheme.surfaceContainerHighest;
    final dividerColor = dividerColorOf(context);

    final sheet = MarkdownStyleSheet(
      p: style,
      pPadding: EdgeInsets.zero,
      code: style.copyWith(
        fontFamily: 'monospace',
        backgroundColor: codeBackgroundColor,
        fontSize: (style.fontSize ?? 14) - 1,
      ),
      codeblockPadding: const EdgeInsets.all(8.0),
      codeblockDecoration: ShapeDecoration(
        color: codeBackgroundColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Radii.small),
        ),
      ),
      blockquote: style,
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      blockquotePadding: const EdgeInsets.only(left: 10, top: 4, bottom: 4),
      a: style.copyWith(
        color: scheme.primary,
        decoration: TextDecoration.underline,
      ),
      h1: style.copyWith(fontSize: 22, fontWeight: FontWeight.w700),
      h1Padding: EdgeInsets.zero,
      h2: style.copyWith(fontSize: 19, fontWeight: FontWeight.w700),
      h2Padding: EdgeInsets.zero,
      h3: style.copyWith(fontSize: 17, fontWeight: FontWeight.w700),
      h3Padding: EdgeInsets.zero,
      h4: style.copyWith(fontSize: 15.5, fontWeight: FontWeight.w600),
      h4Padding: EdgeInsets.zero,
      h5: style.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
      h5Padding: EdgeInsets.zero,
      h6: style.copyWith(fontSize: 13, fontWeight: FontWeight.w600),
      h6Padding: EdgeInsets.zero,
      em: const TextStyle(fontStyle: FontStyle.italic),
      strong: const TextStyle(fontWeight: FontWeight.bold),
      del: const TextStyle(decoration: TextDecoration.lineThrough),
      img: style,
      checkbox: style.copyWith(color: scheme.primary),
      blockSpacing: 8.0,
      listIndent: 24.0,
      listBullet: style,
      listBulletPadding: const EdgeInsets.only(right: 4),
      tableHead: const TextStyle(fontWeight: FontWeight.w600),
      tableBody: style,
      tableHeadAlign: TextAlign.center,
      tablePadding: const EdgeInsets.only(bottom: 4.0),
      tableBorder: TableBorder.all(color: dividerColor),
      tableColumnWidth: const FlexColumnWidth(),
      tableCellsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      tableCellsDecoration: const BoxDecoration(),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: dividerColor)),
      ),
    );

    final normalizedQuery = widget.highlightQuery.trim();
    final hasHighlight = normalizedQuery.isNotEmpty;
    final highlightBg = widget.activeHighlight
        ? scheme.primary
        : scheme.tertiaryContainer;
    final highlightFg = widget.activeHighlight
        ? scheme.onPrimary
        : scheme.onTertiaryContainer;

    return MarkdownBody(
      key: ValueKey(
        hasHighlight
            ? (normalizedQuery.toLowerCase(), widget.activeHighlight)
            : ('', false),
      ),
      data: _promoteStandaloneImageLines(text),
      selectable: widget.selectable,
      softLineBreak: true,
      styleSheet: sheet,
      extensionSet: hasHighlight
          ? md.ExtensionSet(md.ExtensionSet.gitHubFlavored.blockSyntaxes, [
              ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes,
              _SearchHighlightInlineSyntax(normalizedQuery),
            ])
          : md.ExtensionSet.gitHubFlavored,
      blockSyntaxes: [_ParseStartHookSyntax(_handleMarkdownParseStart)],
      inlineSyntaxes: [ColorInlineSyntax(), UnderlineInlineSyntax()],
      builders: {
        'color': ColorElementBuilder(
          linkColor: scheme.primary,
          codeBackgroundColor: codeBackgroundColor,
          highlightBackgroundColor: highlightBg,
          highlightForegroundColor: highlightFg,
          createLinkRecognizer: _createLinkRecognizer,
        ),
        'u': UnderlineElementBuilder(
          linkColor: scheme.primary,
          codeBackgroundColor: codeBackgroundColor,
          highlightBackgroundColor: highlightBg,
          highlightForegroundColor: highlightFg,
          createLinkRecognizer: _createLinkRecognizer,
        ),
        if (hasHighlight)
          'mark': _SearchHighlightElementBuilder(
            backgroundColor: highlightBg,
            foregroundColor: highlightFg,
          ),
      },
      onTapLink: (linkText, href, title) {
        if (href != null && href.isNotEmpty) {
          _handleLinkTap(href);
        }
      },
      imageBuilder: (uri, title, alt) {
        final rawUrl = uri.toString();
        final isAllowedTs =
            uri.scheme.toLowerCase() != 'tsfile' ||
            (widget.channelId != null &&
                parseTsFileImageRef(rawUrl)?.channelId == widget.channelId);
        return _UrlImage(
          url: rawUrl,
          channelId: widget.channelId,
          onTap: isAllowedTs ? widget.onImageTap : null,
          onSave: isAllowedTs ? widget.onImageSave : null,
          extraMenuItems: widget.extraImageMenuItems,
        );
      },
    );
  }
}

/// 在每次 `MarkdownBody._parseMarkdown` 启动时按 `md.Document` 实例触发一次回调，
/// 用于与解析周期 1:1 同步释放上一次解析创建的自定义内联手势识别器。
class _ParseStartHookSyntax extends md.BlockSyntax {
  const _ParseStartHookSyntax(this._onParseStart);

  final void Function(md.Document document) _onParseStart;

  static final RegExp _neverMatches = RegExp(r'(?!)');

  @override
  RegExp get pattern => _neverMatches;

  @override
  bool canParse(md.BlockParser parser) {
    _onParseStart(parser.document);
    return false;
  }

  @override
  md.Node? parse(md.BlockParser parser) => null;
}

/// 解析 `<color hex="#RRGGBB">...</color>` 自定义内联颜色语法。
class ColorInlineSyntax extends md.InlineSyntax {
  ColorInlineSyntax()
    : super(
        r'<color\s+hex="([^"]+)">([\s\S]*?)</color>',
        caseSensitive: false,
        startCharacter: 0x3C,
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final hex = match.group(1)!;
    final content = match.group(2)!;
    final children = parser.document.parseInline(content);
    parser.addNode(md.Element('color', children)..attributes['hex'] = hex);
    return true;
  }
}

/// 解析 `<u>...</u>` 自定义内联下划线语法。
class UnderlineInlineSyntax extends md.InlineSyntax {
  UnderlineInlineSyntax()
    : super(r'<u>([\s\S]*?)</u>', caseSensitive: false, startCharacter: 0x3C);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final content = match.group(1)!;
    final children = parser.document.parseInline(content);
    parser.addNode(md.Element('u', children));
    return true;
  }
}

/// 在 GFM 与自定义内联语法解析之后高亮纯文本搜索词，避免破坏链接或代码跨度。
class _SearchHighlightInlineSyntax extends md.InlineSyntax {
  _SearchHighlightInlineSyntax(String query)
    : super(RegExp.escape(query), caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final text = match.group(0);
    if (text == null || text.isEmpty) {
      return false;
    }
    parser.addNode(md.Element.text('mark', text));
    return true;
  }
}

class _SearchHighlightElementBuilder extends MarkdownElementBuilder {
  _SearchHighlightElementBuilder({
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final Color backgroundColor;
  final Color foregroundColor;

  @override
  Widget visitText(md.Text text, TextStyle? preferredStyle) {
    return Text.rich(
      TextSpan(
        text: text.text,
        style: (preferredStyle ?? const TextStyle()).copyWith(
          backgroundColor: backgroundColor,
          color: foregroundColor,
        ),
      ),
    );
  }
}

/// 渲染带颜色的内联文本。
class ColorElementBuilder extends MarkdownElementBuilder {
  ColorElementBuilder({
    this.linkColor,
    this.codeBackgroundColor,
    this.highlightBackgroundColor,
    this.highlightForegroundColor,
    this.createLinkRecognizer,
  });

  final Color? linkColor;
  final Color? codeBackgroundColor;
  final Color? highlightBackgroundColor;
  final Color? highlightForegroundColor;
  final GestureRecognizer? Function(String? href)? createLinkRecognizer;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final hex = element.attributes['hex'] ?? '';
    final color = _parseHexColor(hex);
    final baseStyle = parentStyle ?? const TextStyle();
    final targetStyle = color == null
        ? baseStyle
        : baseStyle.copyWith(color: color, decorationColor: color);
    final spans = _buildInlineSpans(
      element,
      targetStyle,
      hasExplicitColor: color != null,
      linkColor: linkColor,
      codeBackgroundColor: codeBackgroundColor,
      highlightBackgroundColor: highlightBackgroundColor,
      highlightForegroundColor: highlightForegroundColor,
      createLinkRecognizer: createLinkRecognizer,
    );
    return Text.rich(TextSpan(children: spans));
  }
}

/// 渲染带下划线的内联文本。
class UnderlineElementBuilder extends MarkdownElementBuilder {
  UnderlineElementBuilder({
    this.linkColor,
    this.codeBackgroundColor,
    this.highlightBackgroundColor,
    this.highlightForegroundColor,
    this.createLinkRecognizer,
  });

  final Color? linkColor;
  final Color? codeBackgroundColor;
  final Color? highlightBackgroundColor;
  final Color? highlightForegroundColor;
  final GestureRecognizer? Function(String? href)? createLinkRecognizer;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final baseStyle = parentStyle ?? const TextStyle();
    final targetStyle = baseStyle.copyWith(
      decoration: TextDecoration.underline,
      decorationColor: baseStyle.color,
    );
    final spans = _buildInlineSpans(
      element,
      targetStyle,
      hasExplicitColor: false,
      linkColor: linkColor,
      codeBackgroundColor: codeBackgroundColor,
      highlightBackgroundColor: highlightBackgroundColor,
      highlightForegroundColor: highlightForegroundColor,
      createLinkRecognizer: createLinkRecognizer,
    );
    return Text.rich(TextSpan(children: spans));
  }
}

List<InlineSpan> _buildInlineSpans(
  md.Node node,
  TextStyle style, {
  required bool hasExplicitColor,
  Color? linkColor,
  Color? codeBackgroundColor,
  Color? highlightBackgroundColor,
  Color? highlightForegroundColor,
  GestureRecognizer? linkRecognizer,
  GestureRecognizer? Function(String? href)? createLinkRecognizer,
}) {
  if (node is md.Text) {
    return [
      TextSpan(text: node.text, style: style, recognizer: linkRecognizer),
    ];
  }
  if (node is md.Element) {
    var childStyle = style;
    var childHasExplicitColor = hasExplicitColor;
    var childRecognizer = linkRecognizer;
    switch (node.tag) {
      case 'strong':
      case 'b':
        childStyle = childStyle.copyWith(fontWeight: FontWeight.bold);
      case 'em':
      case 'i':
        childStyle = childStyle.copyWith(fontStyle: FontStyle.italic);
      case 'u':
        childStyle = childStyle.copyWith(
          decoration: TextDecoration.underline,
          decorationColor: childStyle.color,
        );
      case 'del':
      case 's':
        childStyle = childStyle.copyWith(
          decoration: TextDecoration.lineThrough,
          decorationColor: childStyle.color,
        );
      case 'color':
        final color = _parseHexColor(node.attributes['hex'] ?? '');
        if (color != null) {
          childStyle = childStyle.copyWith(
            color: color,
            decorationColor: color,
          );
          childHasExplicitColor = true;
        }
      case 'code':
        childStyle = childStyle.copyWith(
          fontFamily: 'monospace',
          backgroundColor: codeBackgroundColor,
          fontSize: (childStyle.fontSize ?? 14) - 1,
        );
      case 'br':
        return [
          TextSpan(text: '\n', style: childStyle, recognizer: childRecognizer),
        ];
      case 'mark':
        childStyle = childStyle.copyWith(
          backgroundColor: highlightBackgroundColor,
          color: highlightForegroundColor ?? childStyle.color,
        );
      case 'a':
        final effectiveColor = childHasExplicitColor
            ? childStyle.color
            : (linkColor ?? childStyle.color);
        childStyle = childStyle.copyWith(
          color: effectiveColor,
          decoration: TextDecoration.underline,
          decorationColor: effectiveColor,
        );
        childRecognizer =
            createLinkRecognizer?.call(node.attributes['href']) ??
            childRecognizer;
    }
    final children = node.children;
    if (children != null && children.isNotEmpty) {
      return children
          .expand(
            (c) => _buildInlineSpans(
              c,
              childStyle,
              hasExplicitColor: childHasExplicitColor,
              linkColor: linkColor,
              codeBackgroundColor: codeBackgroundColor,
              highlightBackgroundColor: highlightBackgroundColor,
              highlightForegroundColor: highlightForegroundColor,
              linkRecognizer: childRecognizer,
              createLinkRecognizer: createLinkRecognizer,
            ),
          )
          .toList();
    }
    return [
      TextSpan(
        text: node.textContent,
        style: childStyle,
        recognizer: childRecognizer,
      ),
    ];
  }
  return const [];
}

Color? _parseHexColor(String raw) {
  var clean = raw.trim();
  if (clean.startsWith('#')) {
    clean = clean.substring(1);
  }
  if (clean.length == 3) {
    clean = clean.split('').map((c) => '$c$c').join();
  }
  if (clean.length == 6) {
    final val = int.tryParse(clean, radix: 16);
    if (val != null) {
      return Color(0xFF000000 | val);
    }
  } else if (clean.length == 8) {
    final val = int.tryParse(clean, radix: 16);
    if (val != null) {
      return Color(val);
    }
  }
  return null;
}

class _UrlImage extends StatelessWidget {
  const _UrlImage({
    required this.url,
    this.channelId,
    required this.onTap,
    this.onSave,
    this.extraMenuItems = const <PopupMenuItem>[],
  });

  final String url;
  final int? channelId;
  final ValueChanged<String>? onTap;
  final ValueChanged<String>? onSave;
  final List<PopupMenuItem> extraMenuItems;

  @override
  Widget build(BuildContext context) {
    final maxDecodeWidth = (460 * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(1, 1024);
    final image = RemoteImage(
      url: url,
      channelId: channelId,
      cacheWidth: maxDecodeWidth,
    );
    Widget content = _ImageFrame(
      child: onTap == null
          ? image
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onTap!(url),
              child: image,
            ),
    );
    if (onSave != null) {
      final l10n = AppLocalizations.of(context);
      content = ContextMenuRegion(
        menuItems: [
          PopupMenuItem(label: l10n.commonSave, onPressed: () => onSave!(url)),
          ...extraMenuItems,
        ],
        child: content,
      );
    }
    return content;
  }
}

class _ImageFrame extends StatelessWidget {
  const _ImageFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 460, maxHeight: 360),
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(8),
      decoration: ShapeDecoration(
        color: scheme.surfaceContainerHigh,
        shape: AppShape.md,
      ),
      child: child,
    );
  }
}

class _AttachmentCard extends StatelessWidget {
  const _AttachmentCard({required this.attachment, required this.style});

  final Ts6Attachment attachment;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Container(
      constraints: const BoxConstraints(maxWidth: 460),
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: scheme.surfaceContainerHigh,
        shape: AppShape.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.image_rounded, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.chatUnsupportedImage,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  children: [
                    Text(
                      attachment.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      l10n.chatTs6Attachment,
                      style: text.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      formatByteSize(attachment.fileSize),
                      style: text.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                if (attachment.body.isNotEmpty &&
                    attachment.body != attachment.fileName) ...[
                  const SizedBox(height: 4),
                  Text(
                    attachment.body,
                    style: text.bodySmall?.copyWith(color: scheme.onSurface),
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  l10n.chatTs6AttachmentPolicy,
                  style: text.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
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
