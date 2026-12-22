use pulldown_cmark::{Event, HeadingLevel, Parser, Tag, TagEnd};
use std::borrow::Cow;

/// TeamSpeak 命令行转义后的单条命令字节预算上限。
pub const MAX_COMMAND_LINE_BYTES: usize = 9150;

/// 屏幕共享 `respondjoinstreamrequest` 命令除 `sdp` 外的固定字段与参数前缀开销估算（字节）。
pub const STREAM_OFFER_COMMAND_OVERHEAD_BYTES: usize = 160;

/// 计算字符串在 TS3 ServerQuery 转义后的实际字节长度。
///
/// TS3 协议中，空格转为 `\s`，`/` 转为 `\/`，`|` 转为 `\p`，换行转为 `\n` 等，
/// 均会发生 1 字节 -> 2 字节的长度膨胀。
pub fn ts_escaped_len(s: &str) -> usize {
    let mut len = 0;
    for b in s.bytes() {
        match b {
            b' ' | b'/' | b'|' | b'\n' | b'\r' | b'\t' | b'\x08' | b'\x0c' | b'\x0b' | b'\\' => {
                len += 2;
            }
            _ => len += 1,
        }
    }
    len
}

/// 判断屏幕共享 SDP Offer 经 TeamSpeak 命令行转义后是否可放入单条命令预算。
pub fn stream_offer_fits_command(offer_sdp: &str) -> bool {
    ts_escaped_len(offer_sdp).saturating_add(STREAM_OFFER_COMMAND_OVERHEAD_BYTES)
        <= MAX_COMMAND_LINE_BYTES
}

#[inline]
fn ts_escaped_char_len(ch: char) -> usize {
    match ch {
        ' ' | '/' | '|' | '\n' | '\r' | '\t' | '\x08' | '\x0c' | '\x0b' | '\\' => 2,
        _ => ch.len_utf8(),
    }
}

/// 将 Markdown 文本按 Block 转换为 BBCode，并在转义膨胀预算内完成分包。
///
/// 核心不变量：
/// 1. 分包在顶层 Block（段落、列表、代码块、引用等）边界完成，避免在 BBCode 标签中间断开。
/// 2. 分包长度计算以“TS 转义后的实际字节数”为准，杜绝转义后超限导致的截断或拒收。
pub fn markdown_to_bbcode_packets(markdown: &str, max_escaped_bytes: usize) -> Vec<String> {
    const NEWLINE_ESCAPED_LEN: usize = 2;

    let trimmed = markdown.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }

    let blocks = markdown_to_bbcode_blocks(trimmed);
    if blocks.is_empty() {
        return Vec::new();
    }

    let mut packets: Vec<String> = Vec::new();
    let mut current_packet = String::new();
    let mut current_escaped_len = 0usize;

    for block in blocks {
        let block_escaped_len = ts_escaped_len(&block);

        // 如果单个块本身就超过上限（例如极长的无换行单行文字），强制按字符切分
        if block_escaped_len > max_escaped_bytes {
            if !current_packet.is_empty() {
                packets.push(std::mem::take(&mut current_packet));
                current_escaped_len = 0;
            }
            let sub_chunks = split_oversized_block(&block, max_escaped_bytes);
            packets.extend(sub_chunks);
            continue;
        }

        if current_packet.is_empty() {
            current_packet = block;
            current_escaped_len = block_escaped_len;
        } else if current_escaped_len
            .saturating_add(NEWLINE_ESCAPED_LEN)
            .saturating_add(block_escaped_len)
            <= max_escaped_bytes
        {
            current_packet.push('\n');
            current_packet.push_str(&block);
            current_escaped_len += NEWLINE_ESCAPED_LEN + block_escaped_len;
        } else {
            packets.push(std::mem::take(&mut current_packet));
            current_packet = block;
            current_escaped_len = block_escaped_len;
        }
    }

    if !current_packet.is_empty() {
        packets.push(current_packet);
    }

    packets
}

/// 将 Markdown 解析为自包含的 BBCode 顶层块列表。
fn markdown_to_bbcode_blocks(markdown: &str) -> Vec<String> {
    enum Container {
        BlockQuote { has_child: bool },
        Other,
    }

    let parser = Parser::new(markdown);
    let mut blocks = Vec::new();
    let mut current_block = String::new();
    let mut containers: Vec<Container> = Vec::new();
    let mut ignore_text_depth = 0;

    for event in parser {
        match event {
            Event::Start(tag) => {
                if containers.is_empty() {
                    current_block.clear();
                } else if matches!(
                    tag,
                    Tag::Paragraph
                        | Tag::Heading { .. }
                        | Tag::BlockQuote(_)
                        | Tag::CodeBlock(_)
                        | Tag::List(_)
                ) && let Some(Container::BlockQuote { has_child: true }) =
                    containers.last()
                {
                    current_block.push_str("\n\n");
                }

                let is_blockquote = matches!(tag, Tag::BlockQuote(_));
                containers.push(if is_blockquote {
                    Container::BlockQuote { has_child: false }
                } else {
                    Container::Other
                });

                match tag {
                    Tag::Paragraph => {}
                    Tag::Heading { level, .. } => {
                        let size = match level {
                            HeadingLevel::H1 => 16,
                            HeadingLevel::H2 => 14,
                            _ => 12,
                        };
                        current_block.push_str(&format!("[size={size}][b]"));
                    }
                    Tag::BlockQuote(_) => {
                        current_block.push_str("[quote]");
                    }
                    Tag::CodeBlock(_) => {
                        current_block.push_str("[code]");
                    }
                    Tag::List(_) => {
                        current_block.push_str("[list]");
                    }
                    Tag::Item => {
                        current_block.push_str("[*]");
                    }
                    Tag::Emphasis => {
                        current_block.push_str("[i]");
                    }
                    Tag::Strong => {
                        current_block.push_str("[b]");
                    }
                    Tag::Strikethrough => {
                        current_block.push_str("[s]");
                    }
                    Tag::Link { dest_url, .. } => {
                        current_block.push_str(&format!("[url={dest_url}]"));
                    }
                    Tag::Image { dest_url, .. } => {
                        if is_http_url(&dest_url) {
                            current_block.push_str(&format!("[url]{dest_url}[/url]"));
                        } else {
                            current_block.push_str(&format!("[img]{dest_url}[/img]"));
                        }
                        ignore_text_depth += 1;
                    }
                    _ => {}
                }
            }
            Event::End(tag_end) => {
                match tag_end {
                    TagEnd::Paragraph => {}
                    TagEnd::Heading(_) => {
                        current_block.push_str("[/b][/size]");
                    }
                    TagEnd::BlockQuote(_) => {
                        current_block.push_str("[/quote]");
                    }
                    TagEnd::CodeBlock => {
                        current_block.push_str("[/code]");
                    }
                    TagEnd::List(_) => {
                        current_block.push_str("[/list]");
                    }
                    TagEnd::Item => {}
                    TagEnd::Emphasis => {
                        current_block.push_str("[/i]");
                    }
                    TagEnd::Strong => {
                        current_block.push_str("[/b]");
                    }
                    TagEnd::Strikethrough => {
                        current_block.push_str("[/s]");
                    }
                    TagEnd::Link => {
                        current_block.push_str("[/url]");
                    }
                    TagEnd::Image if ignore_text_depth > 0 => {
                        ignore_text_depth -= 1;
                    }
                    _ => {}
                }

                containers.pop();
                if matches!(
                    tag_end,
                    TagEnd::Paragraph
                        | TagEnd::Heading(_)
                        | TagEnd::BlockQuote(_)
                        | TagEnd::CodeBlock
                        | TagEnd::List(_)
                ) && let Some(Container::BlockQuote { has_child }) = containers.last_mut()
                {
                    *has_child = true;
                }
                if containers.is_empty() {
                    let trimmed = current_block.trim();
                    if !trimmed.is_empty() {
                        blocks.push(trimmed.to_string());
                    }
                    current_block.clear();
                }
            }
            Event::Text(text) => {
                if ignore_text_depth == 0 {
                    current_block.push_str(&text);
                }
            }
            Event::Code(code) => {
                current_block.push_str(&format!("[code]{code}[/code]"));
            }
            Event::HardBreak => {
                current_block.push('\n');
            }
            Event::SoftBreak => {
                current_block.push('\n');
            }
            Event::Rule => {
                if containers.is_empty() {
                    blocks.push("[hr]".to_string());
                } else {
                    current_block.push_str("\n[hr]\n");
                }
            }
            Event::Html(html) | Event::InlineHtml(html) => {
                let trimmed = html.trim();
                let lower = trimmed.to_ascii_lowercase();
                if lower == "<u>" {
                    current_block.push_str("[u]");
                } else if lower == "</u>" {
                    current_block.push_str("[/u]");
                } else if lower.starts_with("<color") && lower.ends_with('>') {
                    if let Some(hex) = extract_hex_attr(trimmed) {
                        current_block.push_str(&format!("[color={hex}]"));
                    }
                } else if lower == "</color>" {
                    current_block.push_str("[/color]");
                }
            }
            _ => {}
        }
    }

    if !current_block.trim().is_empty() {
        blocks.push(current_block.trim().to_string());
    }

    blocks
}

/// 超大块兜底切分：按字符边界和转义后预算线性切分。
fn split_oversized_block(block: &str, max_escaped_bytes: usize) -> Vec<String> {
    let mut chunks = Vec::new();
    let mut current = String::new();
    let mut current_escaped_len = 0usize;

    for ch in block.chars() {
        let ch_len = ts_escaped_char_len(ch);
        if current_escaped_len.saturating_add(ch_len) > max_escaped_bytes && !current.is_empty() {
            chunks.push(std::mem::take(&mut current));
            current_escaped_len = 0;
        }
        current.push(ch);
        current_escaped_len = current_escaped_len.saturating_add(ch_len);
    }

    if !current.is_empty() {
        chunks.push(current);
    }

    chunks
}

/// 将接收自 TS3 服务端的 BBCode 文本归一化转为标准 Markdown 与扩展内联标记。
///
/// 遵循 YAGNI：
/// 1. 核心常用子集映射为 Markdown（`[b]`, `[i]`, `[u]`, `[s]`, `[url]`, `[img]`, `[code]`, `[quote]`, `[list]`, `[hr]`）。
/// 2. `[size=...]` 较大字号转为 `### ` 标题，其余剥离。
/// 3. `[color=...]` 统一归一化为 `<color hex="#RRGGBB">...</color>`，非法颜色剥离。
/// 4. `[u]...[/u]` 转为 `<u>...</u>`，保留给前端内联下划线渲染。
/// 5. 其余冷门标签平滑剥离。
pub fn bbcode_to_markdown(raw: &str) -> String {
    let mut text = if raw.contains('\r') {
        Cow::Owned(raw.replace("\r\n", "\n").replace('\r', "\n"))
    } else {
        Cow::Borrowed(raw)
    };

    // 纯文本不含 `[`，无需执行多趟 BBCode 标签扫描与小写拷贝。
    if !text.as_bytes().contains(&b'[') {
        return text.into_owned();
    }

    // 1. 抽取并保护 [code]...[/code]，避免代码块内容被后续 BBCode 规则改写。
    let (protected, code_blocks) = protect_code_blocks(&text);
    text = Cow::Owned(protected);

    // 2. [hr] -> ---
    text = Cow::Owned(replace_tag_simple(&text, "[hr]", "---"));

    // 3. 颜色 [color=...]...[/color] -> 归一化为统一的 <color hex="#RRGGBB">...</color>
    text = Cow::Owned(transform_color_tag(&text));

    // 4. 字号 [size=...]...[/size] -> 若为大字号映射为 ###，其余保留内部文本
    text = Cow::Owned(transform_size_tag(&text));

    // 5. [b]...[/b] -> **...**
    text = Cow::Owned(replace_paired_tag(&text, "b", "**", "**"));

    // 6. [i]...[/i] -> *...*
    text = Cow::Owned(replace_paired_tag(&text, "i", "*", "*"));

    // 7. [u]...[/u] -> <u>...</u>
    text = Cow::Owned(replace_paired_tag(&text, "u", "<u>", "</u>"));

    // 8. [s]...[/s] -> ~~...~~
    text = Cow::Owned(replace_paired_tag(&text, "s", "~~", "~~"));

    // 9. [url=href]label[/url] -> [label](href) & 整行裸 [url]img[/url] -> ![image](<img-url>)
    text = Cow::Owned(transform_url_tag(&text));

    // 10. [img]href[/img] -> ![image](href)
    text = Cow::Owned(transform_img_tag(&text));

    // 11. [quote]...[/quote] -> > ...
    text = Cow::Owned(transform_quote_tag(&text));

    // 12. [list] 与 [*] -> -
    text = Cow::Owned(transform_list_tag(&text));

    // 13. 剥离其它常见样式标签 [center], [left], [right], [font=...] 等
    text = Cow::Owned(strip_paired_tag(&text, "center"));
    text = Cow::Owned(strip_paired_tag(&text, "left"));
    text = Cow::Owned(strip_paired_tag(&text, "right"));
    text = Cow::Owned(strip_paired_tag(&text, "font"));

    restore_code_blocks(&text, &code_blocks)
}

fn replace_tag_simple(source: &str, target: &str, replacement: &str) -> String {
    let lower_src = source.to_ascii_lowercase();
    let lower_target = target.to_ascii_lowercase();
    let mut result = String::with_capacity(source.len());
    let mut last = 0;

    for (pos, _) in lower_src.match_indices(&lower_target) {
        result.push_str(&source[last..pos]);
        result.push_str(replacement);
        last = pos + lower_target.len();
    }
    result.push_str(&source[last..]);
    result
}

fn append_wrapped_lines(
    result: &mut String,
    content: &str,
    open: &str,
    close: &str,
    trim_horizontal_whitespace: bool,
) {
    for (idx, line) in content.split('\n').enumerate() {
        if idx > 0 {
            result.push('\n');
        }
        if trim_horizontal_whitespace {
            let trimmed_start = line.trim_start_matches([' ', '\t']);
            let leading = &line[..line.len() - trimmed_start.len()];
            let core = trimmed_start.trim_end_matches([' ', '\t']);
            let trailing = &trimmed_start[core.len()..];
            if core.is_empty() {
                result.push_str(line);
            } else {
                result.push_str(leading);
                result.push_str(open);
                result.push_str(core);
                result.push_str(close);
                result.push_str(trailing);
            }
        } else if line.trim().is_empty() {
            result.push_str(line);
        } else {
            result.push_str(open);
            result.push_str(line);
            result.push_str(close);
        }
    }
}

fn replace_paired_tag(
    source: &str,
    tag: &str,
    open_replacement: &str,
    close_replacement: &str,
) -> String {
    let open_pattern = format!("[{}]", tag.to_ascii_lowercase());
    let close_pattern = format!("[/{}]", tag.to_ascii_lowercase());
    let trim_horizontal_whitespace = matches!(tag, "b" | "i" | "s");
    let lower = source.to_ascii_lowercase();
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find(&open_pattern) {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);
            let content_start = open_pos + open_pattern.len();

            if let Some(close_rel) = lower[content_start..].find(&close_pattern) {
                let close_pos = content_start + close_rel;
                append_wrapped_lines(
                    &mut result,
                    &source[content_start..close_pos],
                    open_replacement,
                    close_replacement,
                    trim_horizontal_whitespace,
                );
                idx = close_pos + close_pattern.len();
            } else {
                result.push_str(&source[open_pos..content_start]);
                idx = content_start;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

fn strip_paired_tag(source: &str, tag: &str) -> String {
    let open_prefix = format!("[{}", tag.to_ascii_lowercase());
    let close_tag = format!("[/{}]", tag.to_ascii_lowercase());
    let lower = source.to_ascii_lowercase();
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find(&open_prefix) {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);

            // 寻找 open tag 的 ']'
            if let Some(bracket_rel) = lower[open_pos..].find(']') {
                let content_start = open_pos + bracket_rel + 1;
                if let Some(close_rel) = lower[content_start..].find(&close_tag) {
                    let close_pos = content_start + close_rel;
                    result.push_str(&source[content_start..close_pos]);
                    idx = close_pos + close_tag.len();
                } else {
                    result.push_str(&source[open_pos..content_start]);
                    idx = content_start;
                }
            } else {
                result.push_str(&source[open_pos..]);
                break;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

fn normalize_color_name(name: &str) -> Option<&'static str> {
    match name.to_ascii_lowercase().as_str() {
        "black" => Some("#000000"),
        "white" => Some("#ffffff"),
        "red" => Some("#f44336"),
        "green" => Some("#4caf50"),
        "blue" => Some("#2196f3"),
        "yellow" => Some("#ffeb3b"),
        "orange" => Some("#ff9800"),
        "purple" => Some("#9c27b0"),
        "pink" => Some("#e91e63"),
        "cyan" | "aqua" => Some("#00bcd4"),
        "brown" => Some("#795548"),
        "gray" | "grey" => Some("#9e9e9e"),
        "silver" => Some("#c0c0c0"),
        "gold" => Some("#ffd700"),
        "navy" => Some("#000080"),
        "teal" => Some("#008080"),
        "lime" => Some("#00ff00"),
        "magenta" => Some("#ff00ff"),
        "maroon" => Some("#800000"),
        "olive" => Some("#808000"),
        _ => None,
    }
}

fn normalize_color_hex(raw: &str) -> Option<String> {
    let trimmed = raw.trim().trim_matches(['"', '\'']);
    if let Some(named) = normalize_color_name(trimmed) {
        return Some(named.to_string());
    }
    let hex_part = trimmed.strip_prefix('#').unwrap_or(trimmed);
    if hex_part.is_empty() || !hex_part.chars().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    match hex_part.len() {
        3 => {
            let mut out = String::with_capacity(7);
            out.push('#');
            for c in hex_part.chars() {
                out.push(c);
                out.push(c);
            }
            Some(out.to_ascii_lowercase())
        }
        6 => Some(format!("#{}", hex_part.to_ascii_lowercase())),
        8 => Some(format!("#{}", hex_part.to_ascii_lowercase())),
        _ => None,
    }
}

fn extract_hex_attr(html: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let pos = lower.find("hex=")?;
    let rest = &html[pos + 4..];
    let trimmed = rest.trim_start_matches(['"', '\'']);
    let raw = trimmed
        .chars()
        .take_while(|c| c.is_ascii_alphanumeric() || *c == '#')
        .collect::<String>();
    normalize_color_hex(&raw)
}

fn find_matching_close(source: &str, open_prefix: &str, close_tag: &str) -> Option<usize> {
    let lower = source.to_ascii_lowercase();
    let mut depth = 1;
    let mut idx = 0;

    while idx < source.len() && depth > 0 {
        let next_open = lower[idx..].find(open_prefix);
        let next_close = lower[idx..].find(close_tag);

        match (next_open, next_close) {
            (Some(o), Some(c)) if o < c => {
                depth += 1;
                idx += o + open_prefix.len();
            }
            (Some(_), Some(c)) => {
                depth -= 1;
                if depth == 0 {
                    return Some(idx + c);
                }
                idx += c + close_tag.len();
            }
            (None, Some(c)) => {
                depth -= 1;
                if depth == 0 {
                    return Some(idx + c);
                }
                idx += c + close_tag.len();
            }
            _ => break,
        }
    }
    None
}

fn transform_color_tag(source: &str) -> String {
    let lower = source.to_ascii_lowercase();
    let open_prefix = "[color=";
    let close_tag = "[/color]";
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find(open_prefix) {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);

            if let Some(bracket_rel) = lower[open_pos..].find(']') {
                let raw_val = &source[open_pos + open_prefix.len()..open_pos + bracket_rel];
                let content_start = open_pos + bracket_rel + 1;

                if let Some(close_rel) =
                    find_matching_close(&source[content_start..], open_prefix, close_tag)
                {
                    let close_pos = content_start + close_rel;
                    let inner = &source[content_start..close_pos];
                    let transformed_inner = transform_color_tag(inner);

                    if let Some(hex) = normalize_color_hex(raw_val) {
                        append_wrapped_lines(
                            &mut result,
                            &transformed_inner,
                            &format!("<color hex=\"{hex}\">"),
                            "</color>",
                            false,
                        );
                    } else {
                        result.push_str(&transformed_inner);
                    }
                    idx = close_pos + close_tag.len();
                } else {
                    result.push_str(&source[open_pos..content_start]);
                    idx = content_start;
                }
            } else {
                result.push_str(&source[open_pos..]);
                break;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

fn transform_size_tag(source: &str) -> String {
    let lower = source.to_ascii_lowercase();
    let open_prefix = "[size=";
    let close_tag = "[/size]";
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find(open_prefix) {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);

            if let Some(bracket_rel) = lower[open_pos..].find(']') {
                let size_str = &source[open_pos + open_prefix.len()..open_pos + bracket_rel];
                let content_start = open_pos + bracket_rel + 1;

                if let Some(close_rel) = lower[content_start..].find(close_tag) {
                    let close_pos = content_start + close_rel;
                    let inner = &source[content_start..close_pos];

                    let is_large = size_str.contains('+')
                        || size_str
                            .trim_end_matches(|c: char| !c.is_ascii_digit())
                            .parse::<u32>()
                            .map(|s| s >= 14)
                            .unwrap_or(false);

                    if is_large {
                        result.push_str(&format!("### {inner}"));
                    } else {
                        result.push_str(inner);
                    }

                    idx = close_pos + close_tag.len();
                } else {
                    result.push_str(&source[open_pos..content_start]);
                    idx = content_start;
                }
            } else {
                result.push_str(&source[open_pos..]);
                break;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

fn is_http_url(raw: &str) -> bool {
    let lower = raw.trim().to_ascii_lowercase();
    lower.starts_with("http://") || lower.starts_with("https://")
}

fn is_http_image_url(raw: &str) -> bool {
    let trimmed = raw.trim();
    if !is_http_url(trimmed) {
        return false;
    }
    let without_fragment = trimmed.split('#').next().unwrap_or(trimmed);
    let without_query = without_fragment
        .split('?')
        .next()
        .unwrap_or(without_fragment);
    let lower = without_query.to_ascii_lowercase();
    lower.ends_with(".png")
        || lower.ends_with(".jpg")
        || lower.ends_with(".jpeg")
        || lower.ends_with(".gif")
        || lower.ends_with(".webp")
        || lower.ends_with(".avif")
}

fn is_standalone_span(source: &str, start: usize, end: usize) -> bool {
    let line_start = source[..start].rfind('\n').map_or(0, |pos| pos + 1);
    let line_end = source[end..]
        .find('\n')
        .map_or(source.len(), |rel| end + rel);
    source[line_start..start]
        .bytes()
        .all(|b| b == b' ' || b == b'\t')
        && source[end..line_end]
            .bytes()
            .all(|b| b == b' ' || b == b'\t')
}

fn transform_url_tag(source: &str) -> String {
    let lower = source.to_ascii_lowercase();
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find("[url") {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);

            if lower[open_pos..].starts_with("[url=") {
                if let Some(bracket_rel) = lower[open_pos..].find(']') {
                    let url = &source[open_pos + 5..open_pos + bracket_rel];
                    let content_start = open_pos + bracket_rel + 1;

                    if let Some(close_rel) = lower[content_start..].find("[/url]") {
                        let close_pos = content_start + close_rel;
                        let label = &source[content_start..close_pos];
                        result.push_str(&format!("[{label}]({url})"));
                        idx = close_pos + 6;
                    } else {
                        result.push_str(&source[open_pos..content_start]);
                        idx = content_start;
                    }
                } else {
                    result.push_str(&source[open_pos..]);
                    break;
                }
            } else if lower[open_pos..].starts_with("[url]") {
                let content_start = open_pos + 5;
                if let Some(close_rel) = lower[content_start..].find("[/url]") {
                    let close_pos = content_start + close_rel;
                    let url = &source[content_start..close_pos];
                    let trimmed = url.trim();
                    let tag_end = close_pos + 6;
                    if is_standalone_span(source, open_pos, tag_end) && is_http_image_url(trimmed) {
                        result.push_str(&format!("![image](<{trimmed}>)"));
                    } else {
                        result.push_str(&format!("[{url}]({url})"));
                    }
                    idx = tag_end;
                } else {
                    result.push_str(&source[open_pos..content_start]);
                    idx = content_start;
                }
            } else {
                result.push_str(&source[open_pos..open_pos + 4]);
                idx = open_pos + 4;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

fn protect_code_blocks(source: &str) -> (String, Vec<(String, String)>) {
    let lower = source.to_ascii_lowercase();
    if !lower.contains("[code]") {
        return (source.to_string(), Vec::new());
    }
    let mut prefix = "FLSCODEBLOCK".to_string();
    while source.contains(&prefix) {
        prefix.push('_');
    }
    let mut blocks = Vec::new();
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find("[code]") {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);
            let content_start = open_pos + 6;

            if let Some(close_rel) = lower[content_start..].find("[/code]") {
                let close_pos = content_start + close_rel;
                let code = &source[content_start..close_pos];
                let rendered = if code.contains('\n') {
                    format!("```\n{code}\n```")
                } else {
                    format!("`{code}`")
                };
                let token = format!("\u{E000}{prefix}_{}\u{E001}", blocks.len());
                result.push_str(&token);
                blocks.push((token, rendered));
                idx = close_pos + 7;
            } else {
                result.push_str(&source[open_pos..content_start]);
                idx = content_start;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    (result, blocks)
}

fn restore_code_blocks(source: &str, blocks: &[(String, String)]) -> String {
    if blocks.is_empty() {
        return source.to_string();
    }
    let mut out = source.to_string();
    for (token, rendered) in blocks {
        out = out.replace(token, rendered);
    }
    out
}

fn transform_img_tag(source: &str) -> String {
    let lower = source.to_ascii_lowercase();
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find("[img]") {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);
            let content_start = open_pos + 5;

            if let Some(close_rel) = lower[content_start..].find("[/img]") {
                let close_pos = content_start + close_rel;
                let url = &source[content_start..close_pos];
                result.push_str(&format!("![image]({url})"));
                idx = close_pos + 6;
            } else {
                result.push_str(&source[open_pos..content_start]);
                idx = content_start;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

fn transform_quote_tag(source: &str) -> String {
    let lower = source.to_ascii_lowercase();
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find("[quote]") {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);
            let content_start = open_pos + 7;

            if let Some(close_rel) = lower[content_start..].find("[/quote]") {
                let close_pos = content_start + close_rel;
                let quote = &source[content_start..close_pos];
                let formatted: Vec<String> = quote
                    .lines()
                    .map(|line| {
                        if line.is_empty() {
                            ">".to_string()
                        } else {
                            format!("> {line}")
                        }
                    })
                    .collect();
                result.push_str(&formatted.join("\n"));
                idx = close_pos + 8;
                // CommonMark 中引用行后只隔一个换行会被当作懒续行并入引用块，
                // 后续还有正文时补足空行边界。
                let rest = &source[idx..];
                if !rest.trim_start_matches('\n').is_empty() {
                    if rest.starts_with('\n') && !rest.starts_with("\n\n") {
                        result.push('\n');
                    } else if !rest.starts_with('\n') {
                        result.push_str("\n\n");
                    }
                }
            } else {
                result.push_str(&source[open_pos..content_start]);
                idx = content_start;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

fn transform_list_tag(source: &str) -> String {
    let lower = source.to_ascii_lowercase();
    let mut result = String::with_capacity(source.len());
    let mut idx = 0;

    while idx < source.len() {
        if let Some(open_rel) = lower[idx..].find("[list") {
            let open_pos = idx + open_rel;
            result.push_str(&source[idx..open_pos]);

            if let Some(bracket_rel) = lower[open_pos..].find(']') {
                let content_start = open_pos + bracket_rel + 1;

                if let Some(close_rel) = lower[content_start..].find("[/list]") {
                    let close_pos = content_start + close_rel;
                    let list_body = &source[content_start..close_pos];
                    let items = list_body.split("[*]").skip(1);
                    for item in items {
                        let trimmed = item.trim();
                        if !trimmed.is_empty() {
                            result.push_str(&format!("- {trimmed}\n"));
                        }
                    }
                    idx = close_pos + 7;
                } else {
                    result.push_str(&source[open_pos..content_start]);
                    idx = content_start;
                }
            } else {
                result.push_str(&source[open_pos..]);
                break;
            }
        } else {
            result.push_str(&source[idx..]);
            break;
        }
    }

    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn escaped_len_accounts_for_expansion() {
        assert_eq!(ts_escaped_len("a b"), 4); // 'a' (1) + '\s' (2) + 'b' (1)
        assert_eq!(ts_escaped_len("a/b|c"), 7); // 'a'(1) + '\/'(2) + 'b'(1) + '\p'(2) + 'c'(1)
        assert_eq!(ts_escaped_len("\x07"), 1);
        assert_eq!(ts_escaped_len("\x08\x0b\x0c\n\r\t\\"), 14);
    }

    #[test]
    fn stream_offer_fits_command_respects_budget_boundary() {
        let max_escaped_sdp = MAX_COMMAND_LINE_BYTES - STREAM_OFFER_COMMAND_OVERHEAD_BYTES;
        assert!(stream_offer_fits_command(&"a".repeat(max_escaped_sdp)));
        assert!(!stream_offer_fits_command(&"a".repeat(max_escaped_sdp + 1)));
        // Spaces expand 1 -> 2 bytes after TeamSpeak command-line escaping.
        assert!(!stream_offer_fits_command(
            &" ".repeat(max_escaped_sdp / 2 + 1)
        ));
    }

    #[test]
    fn markdown_to_bbcode_converts_core_elements() {
        let md = "# Title\n\n**bold** and *italic* and [link](https://flspeak.org)";
        let packets = markdown_to_bbcode_packets(md, 1024);
        assert_eq!(packets.len(), 1);
        assert!(packets[0].contains("[size=16][b]Title[/b][/size]"));
        assert!(
            packets[0]
                .contains("[b]bold[/b] and [i]italic[/i] and [url=https://flspeak.org]link[/url]")
        );
    }

    #[test]
    fn markdown_to_bbcode_splits_on_block_boundaries_within_budget() {
        let md = "Paragraph 1\n\nParagraph 2\n\nParagraph 3";
        // 限制很小的 byte 预算，强制按 Block 边界分包
        let packets = markdown_to_bbcode_packets(md, 20);
        assert_eq!(packets.len(), 3);
        assert_eq!(packets[0], "Paragraph 1");
        assert_eq!(packets[1], "Paragraph 2");
        assert_eq!(packets[2], "Paragraph 3");
    }

    #[test]
    fn bbcode_to_markdown_normalizes_color_and_underline() {
        let raw = "[b]Bold[/b] [color=red]red text[/color] [u]underlined[/u] [color=#00ff00]green[/color]";
        let md = bbcode_to_markdown(raw);
        assert_eq!(
            md,
            "**Bold** <color hex=\"#f44336\">red text</color> <u>underlined</u> <color hex=\"#00ff00\">green</color>"
        );
    }

    #[test]
    fn bbcode_to_markdown_handles_nested_and_invalid_colors() {
        let nested = "[color=red]outer [color=blue]inner[/color] outer[/color]";
        assert_eq!(
            bbcode_to_markdown(nested),
            "<color hex=\"#f44336\">outer <color hex=\"#2196f3\">inner</color> outer</color>"
        );

        let invalid = "[color=invalid_val]plain text[/color]";
        assert_eq!(bbcode_to_markdown(invalid), "plain text");
    }

    #[test]
    fn markdown_to_bbcode_converts_color_and_underline() {
        let md = r##"<u>underline</u> and <color hex="#f44336">red</color>"##;
        let packets = markdown_to_bbcode_packets(md, 1024);
        assert_eq!(packets.len(), 1);
        assert_eq!(
            packets[0],
            "[u]underline[/u] and [color=#f44336]red[/color]"
        );
    }

    #[test]
    fn bbcode_to_markdown_converts_quotes_and_lists() {
        let raw = "[quote]Quote line[/quote]\n[list][*]Item 1[*]Item 2[/list]";
        let md = bbcode_to_markdown(raw);
        assert!(md.contains("> Quote line"));
        assert!(md.contains("- Item 1"));
        assert!(md.contains("- Item 2"));
    }

    #[test]
    fn bbcode_to_markdown_preserves_newlines_and_handles_multiline_tags() {
        let raw = concat!(
            "[color=#0055ff]Header line\r\n\r\nSub line[/color]\r\n",
            "First line\r",
            "[b]Bold with trailing space [/b]and [color=#00aa00]1. !cmd [arg] [/color]\n",
            "2. !next",
        );
        let md = bbcode_to_markdown(raw);
        assert_eq!(
            md,
            concat!(
                "<color hex=\"#0055ff\">Header line</color>\n\n",
                "<color hex=\"#0055ff\">Sub line</color>\n",
                "First line\n",
                "**Bold with trailing space** and <color hex=\"#00aa00\">1. !cmd [arg] </color>\n",
                "2. !next",
            )
        );
    }

    #[test]
    fn bbcode_to_markdown_handles_unicode_case_length_changes_without_panicking() {
        // U+0130 ('İ', 2 -> 3 bytes), U+212A ('K', 3 -> 1 byte), U+023A ('Ⱥ', 2 -> 3 bytes),
        // U+1E9E ('ẞ', 3 -> 2 bytes): str::to_lowercase() shifts byte offsets across every tag.
        let samples = [
            ("\u{0130}[B]bold[/B]\u{0130}", "\u{0130}**bold**\u{0130}"),
            ("\u{212A}[I]italic[/I]", "\u{212A}*italic*"),
            ("\u{023A}[U]under[/U]", "\u{023A}<u>under</u>"),
            ("\u{1E9E}[S]strike[/S]", "\u{1E9E}~~strike~~"),
            ("\u{0130}[HR]\u{212A}", "\u{0130}---\u{212A}"),
            (
                "\u{0130}[COLOR=red]outer [COLOR=blue]inner \u{0130}[/COLOR] tail[/COLOR]",
                "\u{0130}<color hex=\"#f44336\">outer <color hex=\"#2196f3\">inner \u{0130}</color> tail</color>",
            ),
            (
                "\u{0130}\u{0130}[SIZE=18]Big \u{212A}[/SIZE]",
                "\u{0130}\u{0130}### Big \u{212A}",
            ),
            (
                "\u{0130}[URL=https://example.com/\u{0130}]Visit \u{212A}[/URL]",
                "\u{0130}[Visit \u{212A}](https://example.com/\u{0130})",
            ),
            (
                "\u{0130}[URL]https://example.com/\u{023A}[/URL]",
                "\u{0130}[https://example.com/\u{023A}](https://example.com/\u{023A})",
            ),
            (
                "\u{0130}[IMG]https://example.com/a.png[/IMG]",
                "\u{0130}![image](https://example.com/a.png)",
            ),
            (
                "\u{0130}[CODE]let x = \"\u{0130}\";[/CODE]",
                "\u{0130}`let x = \"\u{0130}\";`",
            ),
            (
                "\u{0130}[QUOTE]Line \u{212A}[/QUOTE]",
                "\u{0130}> Line \u{212A}",
            ),
            (
                "\u{0130}[LIST][*]One \u{0130}[*]Two \u{212A}[/LIST]",
                "\u{0130}- One \u{0130}\n- Two \u{212A}\n",
            ),
            (
                "\u{0130}[CENTER][FONT=mono]Keep \u{023A}[/FONT][/CENTER]",
                "\u{0130}Keep \u{023A}",
            ),
        ];

        for (raw, expected) in samples {
            assert_eq!(bbcode_to_markdown(raw), expected, "input={raw:?}");
        }

        // Unclosed tags after length-changing Unicode must also not panic on slice boundaries.
        for malformed in [
            "\u{0130}[color=red]unclosed",
            "\u{0130}[size=14]unclosed",
            "\u{0130}[url=https://example.com]unclosed",
            "\u{0130}[img]https://example.com/a.png",
            "\u{0130}[code]unclosed",
            "\u{0130}[quote]unclosed",
            "\u{0130}[list][*]unclosed",
            "\u{212A}\u{212A}[color=red]unclosed",
        ] {
            let _ = bbcode_to_markdown(malformed);
        }
    }

    #[test]
    fn quote_roundtrip_separates_reply_and_preserves_paragraphs() {
        let single = "> **Alice**: hello\n\nreceived";
        let packets = markdown_to_bbcode_packets(single, 1024);
        assert_eq!(
            packets,
            vec!["[quote][b]Alice[/b]: hello[/quote]\nreceived"]
        );
        assert_eq!(bbcode_to_markdown(&packets[0]), single);

        let multi = "> **Alice**:\n> first paragraph\n>\n> second paragraph\n\nunderstood";
        let multi_packets = markdown_to_bbcode_packets(multi, 1024);
        assert_eq!(
            multi_packets,
            vec!["[quote][b]Alice[/b]:\nfirst paragraph\n\nsecond paragraph[/quote]\nunderstood"]
        );
        assert_eq!(bbcode_to_markdown(&multi_packets[0]), multi);

        assert_eq!(
            bbcode_to_markdown("[quote]Hello[/quote]Reply"),
            "> Hello\n\nReply"
        );
        assert_eq!(
            bbcode_to_markdown("[quote]Hello[/quote]\n\nReply"),
            "> Hello\n\nReply"
        );
    }

    #[test]
    fn plain_text_fast_path_and_linear_packet_splitting_respect_escaped_byte_budget() {
        let plain = "Hello plain world!\r\nSecond line without tags.\rThird line";
        assert_eq!(
            bbcode_to_markdown(plain),
            "Hello plain world!\nSecond line without tags.\nThird line"
        );
        let ascii_plain = "Just a regular chat message with emoji 🎉 and slashes /|\\";
        assert_eq!(bbcode_to_markdown(ascii_plain), ascii_plain);

        // Verify ts_escaped_char_len matches ts_escaped_len for ASCII, escaped, and multi-byte chars.
        for ch in [
            'a',
            ' ',
            '/',
            '|',
            '\n',
            '\\',
            '\u{00E9}',
            '\u{4E2D}',
            '\u{1F389}',
        ] {
            let mut s = String::new();
            s.push(ch);
            assert_eq!(ts_escaped_char_len(ch), ts_escaped_len(&s));
        }

        // Large single block with mixed ASCII, escaped characters, and multi-byte UTF-8.
        let large_block = "a /|\\\n\u{1F389}\u{4E2D}".repeat(4000);
        let max_budget = 256;
        let chunks = split_oversized_block(&large_block, max_budget);
        assert!(chunks.len() > 10);
        for chunk in &chunks {
            assert!(
                ts_escaped_len(chunk) <= max_budget,
                "chunk exceeded budget: {} > {}",
                ts_escaped_len(chunk),
                max_budget
            );
        }
        assert_eq!(chunks.concat(), large_block);

        // Many paragraph blocks packed linearly within budget.
        let many_blocks = (0..500)
            .map(|i| format!("paragraph-{i} with spaces / pipes |"))
            .collect::<Vec<_>>()
            .join("\n\n");
        let packets = markdown_to_bbcode_packets(&many_blocks, 512);
        assert!(packets.len() > 10);
        for packet in &packets {
            assert!(ts_escaped_len(packet) <= 512);
        }
    }

    #[test]
    fn http_images_use_url_wire_format_and_preserve_tsfile_and_legacy_img() {
        let http_img = "![](https://i.146514.xyz/202612/abc.webp)";
        let packets = markdown_to_bbcode_packets(http_img, 1024);
        assert_eq!(
            packets,
            vec!["[url]https://i.146514.xyz/202612/abc.webp[/url]"]
        );
        assert_eq!(
            bbcode_to_markdown(&packets[0]),
            "![image](<https://i.146514.xyz/202612/abc.webp>)"
        );

        let tsfile = "![](tsfile://42/flspeak-images/shot.png)";
        assert_eq!(
            markdown_to_bbcode_packets(tsfile, 1024),
            vec!["[img]tsfile://42/flspeak-images/shot.png[/img]"]
        );
        assert_eq!(
            bbcode_to_markdown("[img]https://example.com/legacy.png[/img]"),
            "![image](https://example.com/legacy.png)"
        );
        assert_eq!(
            bbcode_to_markdown("[url]http://example.com/pic.PNG?w=200#top[/url]"),
            "![image](<http://example.com/pic.PNG?w=200#top>)"
        );
        assert_eq!(
            bbcode_to_markdown("[url]https://example.com/pic.avif[/url]"),
            "![image](<https://example.com/pic.avif>)"
        );
        assert_eq!(
            bbcode_to_markdown("[url=https://example.com/pic.png]Open image[/url]"),
            "[Open image](https://example.com/pic.png)"
        );
        assert_eq!(
            bbcode_to_markdown("[url]https://example.com/page?next=a.png[/url]"),
            "[https://example.com/page?next=a.png](https://example.com/page?next=a.png)"
        );
        assert_eq!(
            bbcode_to_markdown("see [url]https://example.com/inline.png[/url] here"),
            "see [https://example.com/inline.png](https://example.com/inline.png) here"
        );
        assert_eq!(
            bbcode_to_markdown("before\n  [url]https://example.com/line.png[/url]  \nafter"),
            "before\n  ![image](<https://example.com/line.png>)  \nafter"
        );
        assert_eq!(
            bbcode_to_markdown("[code][url]https://example.com/code.png[/url][/code]"),
            "`[url]https://example.com/code.png[/url]`"
        );
        assert_eq!(
            bbcode_to_markdown("[code][img]https://example.com/code.png[/img][/code]"),
            "`[img]https://example.com/code.png[/img]`"
        );
        assert_eq!(
            bbcode_to_markdown("[code]\n[url]https://example.com/code.png[/url]\n[/code]"),
            "```\n\n[url]https://example.com/code.png[/url]\n\n```"
        );
    }
}
