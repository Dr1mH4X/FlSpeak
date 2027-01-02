// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => 'FlSpeak';

  @override
  String get appName => 'FlSpeak';

  @override
  String get homeTitle => '主页';

  @override
  String get sidebarCollapse => '收起侧边栏';

  @override
  String get sidebarExpand => '展开侧边栏';

  @override
  String get windowPin => '置顶';

  @override
  String get windowUnpin => '取消置顶';

  @override
  String get windowMinimize => '最小化';

  @override
  String get windowMaximize => '最大化';

  @override
  String get windowRestore => '还原';

  @override
  String get commonClose => '关闭';

  @override
  String get commonCancel => '取消';

  @override
  String get commonDone => '完成';

  @override
  String get commonCopy => '复制';

  @override
  String get commonCopied => '已复制';

  @override
  String get loggingUnavailable => '文件日志不可用';

  @override
  String get commonRetry => '重试';

  @override
  String get connectAddressLabel => '服务器地址';

  @override
  String get connectAddressHint => 'ts.example.com';

  @override
  String get connectNicknameLabel => '昵称';

  @override
  String nicknameInvalidLength(int min, int max) {
    return '昵称需为 $min–$max 个字符';
  }

  @override
  String get serverLabelField => '备注名（可选）';

  @override
  String get serverLabelHint => '例如：旅行摄影社';

  @override
  String get serverAdd => '添加服务器';

  @override
  String get serverRemove => '移除';

  @override
  String get serverRemoveFromList => '从列表移除';

  @override
  String get serverRemoveTitle => '移除服务器？';

  @override
  String serverRemoveBody(String label) {
    return '“$label”会从列表移除；本机聊天记录仍会保留。';
  }

  @override
  String get serverAddAndConnect => '添加并连接';

  @override
  String get serverAddAndConnecting => '正在添加…';

  @override
  String get serverAddressRequired => '请输入服务器地址。';

  @override
  String get serverInvalidAddress => '服务器地址非法。';

  @override
  String get serverDisconnect => '断开';

  @override
  String get serverEmptyTitle => '还没有服务器';

  @override
  String get serverEmptyAction => '添加第一台服务器';

  @override
  String get serversTitle => '服务器';

  @override
  String get sessionConnected => '已连接';

  @override
  String get sessionConnecting => '正在连接…';

  @override
  String get sessionLastConnectedNever => '还没连接过';

  @override
  String get sessionLastConnectedJustNow => '刚刚';

  @override
  String sessionLastConnectedMinutes(int count) {
    return '$count 分钟前';
  }

  @override
  String sessionLastConnectedHours(int count) {
    return '$count 小时前';
  }

  @override
  String get sessionLastConnectedYesterday => '昨天';

  @override
  String sessionLastConnectedDays(int count) {
    return '$count 天前';
  }

  @override
  String get workspaceReturn => '返回工作区';

  @override
  String get identityCurrent => '当前身份';

  @override
  String get identityManage => '管理身份';

  @override
  String get identityTitle => '身份';

  @override
  String get identityRename => '修改昵称';

  @override
  String get identitySave => '保存';

  @override
  String get identityCancel => '取消';

  @override
  String identityUpgrading(int target) {
    return '正在把身份等级提升到 $target…';
  }

  @override
  String identityUpgraded(int level) {
    return '身份等级已提升到 $level，正在重连…';
  }

  @override
  String get avatarManage => '管理头像';

  @override
  String get avatarTitle => '头像';

  @override
  String get avatarChoose => '选择图片';

  @override
  String get avatarDelete => '删除头像';

  @override
  String get avatarTooLarge => '所选图片过大';

  @override
  String avatarTooLargeWithLimit(String limit) {
    return '所选图片过大，上限为 $limit';
  }

  @override
  String get avatarPermissionDenied => '你在该服务器不能更换头像';

  @override
  String get avatarUnsupportedFormat => '请选择 PNG、JPEG、GIF 或 WebP 图片';

  @override
  String get avatarUnavailable => '头像未能更新，请重试';

  @override
  String get avatarRequiresConnection => '连接服务器后可管理头像';

  @override
  String get workspaceDropped => '连接丢失';

  @override
  String get workspaceRetrying => '正在重试…';

  @override
  String get workspaceNoChannels => '服务器还没有频道。';

  @override
  String get workspaceOpenMenu => '打开频道菜单';

  @override
  String get channelPasswordProtected => '需要频道密码';

  @override
  String get channelJoinMenu => '加入频道';

  @override
  String get channelPaneResize => '调整频道栏宽度';

  @override
  String get streamViewerResize => '调整屏幕共享高度';

  @override
  String get voiceMute => '静音';

  @override
  String get voiceUnmute => '取消静音';

  @override
  String get voiceDeafen => '关闭声音';

  @override
  String get voiceUndeafen => '打开扬声器';

  @override
  String get memberMicMuted => '麦克风已静音';

  @override
  String get memberSpeakerMuted => '扬声器已静音';

  @override
  String get memberNoMicHardware => '无麦克风';

  @override
  String get memberNoSpeakerHardware => '无扬声器';

  @override
  String get memberOutputOnlyMuted => '仅关闭声音';

  @override
  String get memberAway => '离开';

  @override
  String memberAwayWith(Object message) {
    return '离开：$message';
  }

  @override
  String get memberSpeaking => '正在说话';

  @override
  String get voiceAway => '标记离开';

  @override
  String get voiceUnaway => '取消离开';

  @override
  String get voiceMicUnavailable => '麦克风不可用';

  @override
  String get voiceSpeakerUnavailable => '扬声器不可用';

  @override
  String get voiceMicPermissionDenied => '未授予麦克风权限，当前仅可收听';

  @override
  String get voiceMicPermissionSettings => '请在系统设置中开启麦克风权限';

  @override
  String voiceReconnectingAttempt(int attempt) {
    return '正在重连（第 $attempt 次）…';
  }

  @override
  String get chatTabMessages => '消息';

  @override
  String get chatTabMedia => '媒体';

  @override
  String chatComposerHintTo(String target) {
    return '发送到 $target';
  }

  @override
  String get chatSend => '发送';

  @override
  String get chatScopeTitle => '发送范围';

  @override
  String get chatScopeChannel => '本频道';

  @override
  String get chatScopeServer => '整个服务器';

  @override
  String get chatScopeDirect => '私聊';

  @override
  String get chatServerTitle => '服务器消息';

  @override
  String get chatScopeUnread => '发送范围，有未读消息';

  @override
  String get chatUnread => '有未读消息';

  @override
  String get chatUnsupportedImage => '不支持的图片格式';

  @override
  String get chatImageLoading => '正在加载图片…';

  @override
  String get chatImageLoadFailed => '图片加载失败';

  @override
  String get chatTs6Attachment => 'TS6 官方附件';

  @override
  String get chatTs6AttachmentPolicy => '不支持下载此附件。';

  @override
  String get chatDirectTag => '私聊';

  @override
  String get mediaEmpty => '此频道暂无图片';

  @override
  String get mediaViewerTitle => '媒体浏览';

  @override
  String get mediaPrevious => '上一个';

  @override
  String get mediaNext => '下一个';

  @override
  String get settingsTitle => '设置';

  @override
  String get settingsSectionCall => '通话';

  @override
  String get settingsSectionPreferences => '偏好';

  @override
  String get settingsSectionData => '数据';

  @override
  String get settingsSectionOther => '其他';

  @override
  String get settingsVoice => '语音';

  @override
  String get settingsAbout => '关于';

  @override
  String get settingsLanguage => '语言';

  @override
  String get settingsLanguageSystem => '跟随系统';

  @override
  String get settingsTheme => '外观';

  @override
  String get settingsThemeSystem => '跟随系统';

  @override
  String get settingsThemeLight => '浅色';

  @override
  String get settingsThemeDark => '深色';

  @override
  String get settingsVoiceMicrophone => '麦克风';

  @override
  String get settingsVoiceDevices => '设备';

  @override
  String get settingsVoiceDisplay => '显示';

  @override
  String get settingsPttMode => '按住说话';

  @override
  String get settingsPttHotkey => '按住说话快捷键';

  @override
  String get settingsHotkeys => '快捷键';

  @override
  String get settingsHotkeysSection => '快捷键';

  @override
  String get settingsHotkeyToggleMic => '开关麦克风';

  @override
  String get settingsHotkeyToggleSpeaker => '开关扬声器';

  @override
  String get settingsHotkeyPushToTalk => '按住说话';

  @override
  String get settingsHotkeyToggleAway => '切换「离开」状态';

  @override
  String get settingsHotkeyToggleVoiceMode => '切换发言模式';

  @override
  String get settingsHotkeyRecordConflict => '该快捷键已被占用。';

  @override
  String get settingsHotkeyRecordModifierOnly => '请包含一个非修饰键。';

  @override
  String get settingsHotkeyRecordModifierNotAllowed => '按住说话仅支持单键。';

  @override
  String get settingsHotkeyRecordUnsupported => '不支持该按键。';

  @override
  String get settingsMicHotkey => '开关麦克风快捷键';

  @override
  String get settingsPttHotkeyNone => '未设置';

  @override
  String get settingsPttHotkeyRecordTitle => '录制快捷键';

  @override
  String get settingsPttHotkeyRecordHint => '按下任意键…（Esc 取消）';

  @override
  String get settingsPttHotkeyClear => '清除';

  @override
  String get settingsPttHotkeyInAppOnly => '仅应用内';

  @override
  String get settingsPttHotkeyPermissionRequired => '需要输入监控权限';

  @override
  String get settingsPttHotkeyPortalPermissionRequired => '全局快捷键未授权';

  @override
  String get settingsPttHotkeyGrantPermission => '去授权';

  @override
  String get settingsNoiseSuppression => '降噪';

  @override
  String get settingsMicGain => '麦克风增益';

  @override
  String get settingsMicGainReset => '重置麦克风增益';

  @override
  String get settingsMicTest => '测试麦克风';

  @override
  String get settingsMicTestStart => '开始测试';

  @override
  String get settingsMicTestStop => '停止';

  @override
  String get micTestAwayMessage => '测试麦克风';

  @override
  String get settingsInputDevice => '麦克风';

  @override
  String get settingsOutputDevice => '扬声器';

  @override
  String get settingsVoiceMeter => '音频显示';

  @override
  String get settingsVoiceMeterMic => '发送音频';

  @override
  String get settingsVoiceMeterReceived => '接收音频';

  @override
  String get settingsDeviceDefault => '系统默认';

  @override
  String get settingsAudioUnavailable => '音频设备不可用';

  @override
  String get settingsAudioLoading => '正在读取音频设备…';

  @override
  String get settingsAutoCheckUpdate => '自动检查更新';

  @override
  String get settingsLogLevel => '日志等级';

  @override
  String connectGreetingMorning(String name) {
    return '上午好，$name';
  }

  @override
  String connectGreetingAfternoon(String name) {
    return '下午好，$name';
  }

  @override
  String connectGreetingEvening(String name) {
    return '晚上好，$name';
  }

  @override
  String connectGreetingLateNight(String name) {
    return '夜深了，$name';
  }

  @override
  String get connectGreetingHello => '你好';

  @override
  String get connectGreetingWelcomeBack => '欢迎回来';

  @override
  String get connectPromptWhere => '今天去哪聊？';

  @override
  String get connectPromptDoing => '今天做点什么？';

  @override
  String get connectPromptHopIn => '选个频道开麦？';

  @override
  String get serverSearchLabel => '搜索服务器';

  @override
  String get serverSearchEmpty => '没有匹配的服务器';

  @override
  String get membersTitle => '频道成员';

  @override
  String get memberDetails => '用户详情';

  @override
  String get memberNickname => '昵称';

  @override
  String get memberUid => '唯一标识';

  @override
  String get memberChannel => '所在频道';

  @override
  String get memberGroups => '权限组';

  @override
  String get memberUnavailable => '该用户已离线';

  @override
  String get serverEdit => '编辑服务器';

  @override
  String get commonSave => '保存';

  @override
  String get serverSaving => '正在保存…';

  @override
  String get networkStatus => '网络状态';

  @override
  String get networkMeasuring => '正在检测网络';

  @override
  String get networkDegraded => '网络不稳定';

  @override
  String get networkPoor => '网络质量差';

  @override
  String get networkPing => 'Ping';

  @override
  String get networkJitter => '抖动';

  @override
  String get networkLossIn => '丢包（入）';

  @override
  String get networkLossOut => '丢包（出）';

  @override
  String get networkUnavailable => '暂无数据';

  @override
  String networkMilliseconds(String value) {
    return '$value 毫秒';
  }

  @override
  String get voiceConnected => '语音已连接';

  @override
  String get memberListening => '正在频道中';

  @override
  String get appearancePreview => '外观';

  @override
  String get serverIconTitle => '选择服务器图标';

  @override
  String get serverIconChange => '更换图标';

  @override
  String get serverIconAuto => '跟随服务器';

  @override
  String get serverIconCommunity => '社区';

  @override
  String get serverIconGaming => '游戏';

  @override
  String get serverIconMusic => '音乐';

  @override
  String get serverIconWork => '工作';

  @override
  String get serverIconTerminal => '终端';

  @override
  String get serverIconFavorite => '喜爱';

  @override
  String get serverIconPlanet => '星球';

  @override
  String get serverIconCoffee => '咖啡';

  @override
  String get serverIconRocket => '火箭';

  @override
  String get serverIconScience => '探索';

  @override
  String get channelIconRetry => '重新加载频道图标';

  @override
  String get chatRecipientUnavailable => '私聊对象已离线';

  @override
  String get chatChannelUnavailable => '请先进入此频道再发送消息';

  @override
  String get chatDirectAction => '私信';

  @override
  String get pokeAction => '戳一戳';

  @override
  String get pokeMessage => '消息';

  @override
  String pokeTitle(String name) {
    return '戳一戳 $name';
  }

  @override
  String pokeSent(String name) {
    return '已戳了 $name 一下';
  }

  @override
  String pokeReceived(String name, String message) {
    return '$name 戳了你一下：$message';
  }

  @override
  String pokeReceivedEmpty(String name) {
    return '$name 戳了你一下';
  }

  @override
  String memberActions(String name) {
    return '$name 的操作';
  }

  @override
  String get chatDestinationChanged => '发送目标已变更，请确认后重试';

  @override
  String get chatImageTooLarge => '图片不能超过 20 MiB';

  @override
  String chatImageTooLargeWithLimit(String limit) {
    return '图片不能超过 $limit';
  }

  @override
  String get chatImageUnsupportedFormat => '请选择 PNG、JPEG、GIF 或 WebP 图片';

  @override
  String get chatImageInputFailed => '无法读取图片，请重新选择';

  @override
  String get chatAttachImage => '添加图片';

  @override
  String get chatRemoveImage => '移除图片';

  @override
  String get chatQuote => '引用';

  @override
  String get chatSelectMessages => '多选';

  @override
  String chatSelectedCount(int count) {
    return '已选 $count 条';
  }

  @override
  String get imageHostTitle => '图片上传';

  @override
  String get imageHostRequired => '请先在图片上传设置中配置图床';

  @override
  String get imageHostStorageFailed => '无法读取图片上传配置';

  @override
  String get imageHostUploadBase => 'HTTP PUT 上传地址';

  @override
  String get imageHostPublicBase => '图片访问地址';

  @override
  String get imageHostToken => '访问令牌（可选）';

  @override
  String get imageHostRemove => '清除配置';

  @override
  String get imageHostSave => '保存';

  @override
  String get imageHostErrorInvalid => '图床地址无效';

  @override
  String get imageHostErrorBlocked => '图床地址已被阻止';

  @override
  String get imageHostErrorConnection => '无法连接到图床';

  @override
  String get imageHostErrorInternal => '图床操作失败';

  @override
  String get imageHostUploadHint => 'https://upload.example.com/images/';

  @override
  String get imageHostPublicHint => 'https://images.example.com/';

  @override
  String get channelPasswordTitle => '频道需要密码';

  @override
  String get channelPasswordLabel => '频道密码';

  @override
  String get channelPasswordWrong => '密码不正确，请重试';

  @override
  String get memberPermissions => '权限管理';

  @override
  String get permissionsUnavailable => '暂时无法读取权限';

  @override
  String get serverGroups => '服务器权限组';

  @override
  String get channelGroups => '频道权限组';

  @override
  String get groupInherited => '已继承';

  @override
  String groupInheritedFrom(String channel) {
    return '继承自 $channel';
  }

  @override
  String get groupActionUnavailable => '无法修改该权限组';

  @override
  String get chatTabFiles => '文件';

  @override
  String get chatTabDetails => '详情';

  @override
  String get fileParent => '上级目录';

  @override
  String get fileDownload => '下载文件';

  @override
  String get fileUnlock => '打开';

  @override
  String get fileListEmpty => '此频道暂无文件';

  @override
  String get fileDownloadFailed => '文件下载或保存失败，请重试';

  @override
  String get fileDownloadSaved => '文件已保存';

  @override
  String get noticeVoiceInputUnavailable => '麦克风输入不可用';

  @override
  String get noticeVoiceOutputUnavailable => '音频输出不可用';

  @override
  String get noticeVoiceCodecUnavailable => '无法读取频道编码';

  @override
  String get noticeVoiceCodecUnsupported => '频道编码不受支持';

  @override
  String get noticeVoiceCaptureFailed => '音频采集失败';

  @override
  String get noticeVoicePlaybackFailed => '音频播放失败';

  @override
  String get noticeVoiceCodecFailed => '音频编码失败';

  @override
  String get noticeVoiceSyncFailed => '语音状态同步失败，将自动重试';

  @override
  String get noticeHotkeyInAppOnly => '全局快捷键不可用，当前仅应用内生效';

  @override
  String get noticePttHotkeyPermissionDenied => '全局快捷键需要输入监控权限，当前仅应用内生效';

  @override
  String get noticePttHotkeyPortalPermissionDenied => '全局快捷键未授权，在系统设置中重置';

  @override
  String get noticeConnectionLost => '连接已断开';

  @override
  String get noticeKicked => '你已被移出服务器';

  @override
  String get noticeKickedChannel => '你已被踢出频道';

  @override
  String noticeKickedChannelWithReason(String reason) {
    return '你已被踢出频道：$reason';
  }

  @override
  String noticeKickedServerWithReason(String reason) {
    return '你已被踢出服务器：$reason';
  }

  @override
  String get noticeBanned => '你已被服务器封禁';

  @override
  String noticeBannedWithReason(String reason) {
    return '你已被服务器封禁：$reason';
  }

  @override
  String get noticeFloodBanned => '连接过于频繁，已被服务器临时限流，请几分钟后重试';

  @override
  String noticeFloodBannedWithDuration(String duration) {
    return '连接过于频繁，已被服务器临时限流，请于 $duration 后重试';
  }

  @override
  String get noticeBanPermanent => '永久';

  @override
  String noticeBanDurationSeconds(int count) {
    return '$count 秒';
  }

  @override
  String noticeBanDurationMinutes(int count) {
    return '$count 分钟';
  }

  @override
  String noticeBanDurationHours(int count) {
    return '$count 小时';
  }

  @override
  String noticeBanDurationDays(int count) {
    return '$count 天';
  }

  @override
  String get noticeConnectFailed => '无法连接到服务器';

  @override
  String get noticeConnectTimeout => '连接超时';

  @override
  String get noticeConnectDenied => '服务器拒绝了连接';

  @override
  String get noticeInvalidParameterSize => '昵称或参数长度不符合服务器要求，请使用 3–30 个字符';

  @override
  String get noticeReconnectExhausted => '重连次数已用尽';

  @override
  String get noticeIdentityReadFailed => '无法读取身份';

  @override
  String get noticeIdentityUpgradeFailed => '身份提升失败';

  @override
  String get noticeIdentityThreadFailed => '无法启动身份提升';

  @override
  String get noticeHistoryWriteFailed => '无法保存消息历史';

  @override
  String get noticeHistoryCompactFailed => '无法压缩消息历史';

  @override
  String get noticeSettingsLoadFailed => '无法加载设置';

  @override
  String get noticeActorStartFailed => '无法启动连接服务';

  @override
  String get noticeScreenShareAudioEchoWarning => '系统声音可能包含频道语音并产生回声';

  @override
  String get noticeScreenShareWindowAudioUnavailable => '无法采集该窗口声音，当前仅共享画面';

  @override
  String get noticeScreenShareAudioEnded => '共享声音已中断，画面继续共享';

  @override
  String get noticeScreenShareUnsupported => '当前服务器不支持屏幕共享';

  @override
  String get noticeUnknown => '操作失败';

  @override
  String get errorInvalidAddress => '服务器地址无效';

  @override
  String get errorBlockedAddress => '该地址已被阻止';

  @override
  String get errorConnectionFailed => '无法连接到服务器';

  @override
  String get errorInternal => '发生内部错误';

  @override
  String get errorPermissionDenied => '权限不足';

  @override
  String get fileConnectionChanged => '连接已变化，请重新下载';

  @override
  String get fileCleanupFailed => '临时下载文件未能清理';

  @override
  String get kickChannel => '踢出频道';

  @override
  String get kickServer => '踢出服务器';

  @override
  String kickChannelConfirm(String nickname) {
    return '将 $nickname 移出当前频道？对方将返回服务器默认频道。';
  }

  @override
  String kickServerConfirm(String nickname) {
    return '将 $nickname 踢出服务器？此操作不会封禁对方。';
  }

  @override
  String get kickReason => '原因（可选）';

  @override
  String get kickConfirm => '确认踢出';

  @override
  String kickSent(String nickname) {
    return '已踢出 $nickname';
  }

  @override
  String get kickTargetUnavailable => '成员已离线或更换频道，请重新选择';

  @override
  String get kickConnectionChanged => '连接已变化，请重试。';

  @override
  String get channelDetails => '频道详情';

  @override
  String get channelDescription => '频道简介';

  @override
  String get channelDescriptionEmpty => '此频道暂无简介';

  @override
  String get channelDescriptionFailed => '获取频道简介失败';

  @override
  String get aboutSubtitle => '又一个跨平台、开源的 TeamSpeak 客户端';

  @override
  String get aboutSourceAndFeedback => '项目与源码';

  @override
  String get aboutWebsite => '项目官网';

  @override
  String get aboutWebsiteAction => '访问';

  @override
  String get aboutSourceCode => '开源代码';

  @override
  String get aboutIssueTracker => '问题反馈';

  @override
  String updateAvailableBadge(String version) {
    return '有新版本 $version';
  }

  @override
  String get updateCheck => '检查更新';

  @override
  String get updateDiscoverNewVersion => '发现新版本';

  @override
  String get updateUpToDate => '已是最新版本';

  @override
  String get updateGoDownload => '前往下载';

  @override
  String get updateNoLongerRemind => '不再提醒';

  @override
  String get updateCheckFailed => '检查更新失败，请稍后重试';

  @override
  String get aboutLicense => '许可证';

  @override
  String get aboutOpenSourceNotices => '开源软件声明';

  @override
  String get aboutOpenSourceNoticesFailed => '无法加载开源软件声明';

  @override
  String get aboutCopySuccess => '链接已复制到剪贴板';

  @override
  String get streamSharing => '正在共享屏幕';

  @override
  String get streamWatch => '观看';

  @override
  String streamWatchMember(String name) {
    return '观看 $name 的屏幕共享';
  }

  @override
  String get streamWatchScreen => '观看屏幕共享';

  @override
  String get streamWatching => '正在观看';

  @override
  String get streamStopWatching => '关闭观看';

  @override
  String get streamConnecting => '正在连接画面…';

  @override
  String get streamMute => '静音画面';

  @override
  String get streamUnmute => '取消静音画面';

  @override
  String get streamVolume => '共享音量';

  @override
  String get streamExpand => '展开画面';

  @override
  String get streamCollapse => '收起画面';

  @override
  String get streamFullscreen => '全屏观看';

  @override
  String get streamExitFullscreen => '退出全屏';

  @override
  String get streamWindowFullscreen => '窗口全屏';

  @override
  String get streamExitWindowFullscreen => '退出窗口全屏';

  @override
  String get streamEndedStopped => '对方已结束屏幕共享';

  @override
  String get streamEndedRejected => '观看请求被拒绝';

  @override
  String get streamEndedRemoved => '已从屏幕共享中移除';

  @override
  String get streamNegotiationFailed => '屏幕共享直连失败，请重试';

  @override
  String get streamStartShare => '共享屏幕';

  @override
  String get streamStopShare => '停止共享';

  @override
  String get streamPublishing => '正在共享';

  @override
  String streamViewerCount(int count) {
    return '$count 人观看';
  }

  @override
  String get streamPreviewShow => '展开本地预览';

  @override
  String get streamPreviewHide => '收起本地预览';

  @override
  String get streamPublishFailed => '无法启动屏幕共享，请检查屏幕录制权限后重试';

  @override
  String get streamPickerTitle => '选择共享内容';

  @override
  String get streamPickerScreens => '整个屏幕';

  @override
  String get streamPickerWindows => '应用窗口';

  @override
  String get streamPickerRefresh => '刷新列表';

  @override
  String get streamPickerLoadFailed => '无法读取屏幕和窗口列表，请检查屏幕录制权限后重试';

  @override
  String get streamPickerEmpty => '未检测到可共享的屏幕或窗口';

  @override
  String get streamPickerResolution => '清晰度';

  @override
  String get streamPickerFrameRate => '帧率';

  @override
  String get streamPickerShareAudio => '共享声音';

  @override
  String get streamPickerAudioScopeWindow => '仅该窗口的声音';

  @override
  String get streamPickerAudioScopeSystem => '系统声音';

  @override
  String get streamPickerAudioScopeSystemWithEcho => '系统声音（可能包含频道语音）';

  @override
  String get streamPickerWindowAudioUnsupportedSession => '当前桌面会话不支持采集窗口声音';

  @override
  String get streamPickerWindowAudioUnsupportedSystem => '当前系统不支持采集窗口声音';

  @override
  String get streamPickerScreenAudioUnsupportedSystem => '当前系统不支持采集系统声音';

  @override
  String get streamPickerStart => '开始共享';

  @override
  String get streamAndroidDefaultSourceName => '设备屏幕';

  @override
  String get settingsScreenShare => '屏幕共享';

  @override
  String get settingsScreenShareCapture => '默认画质';

  @override
  String get settingsScreenShareResolution => '默认分辨率';

  @override
  String get settingsScreenShareResolution720p => '720p';

  @override
  String get settingsScreenShareResolution1080p => '1080p';

  @override
  String get settingsScreenShareFrameRate => '默认帧率';

  @override
  String get settingsScreenShareFrameRate30 => '30 FPS';

  @override
  String get settingsScreenShareFrameRate60 => '60 FPS';

  @override
  String get settingsScreenShareEncoding => '编码与网络策略';

  @override
  String get settingsScreenShareCodec => '视频编码与硬件加速';

  @override
  String get settingsScreenShareCodecVp8 => 'VP8 优先';

  @override
  String get settingsScreenShareCodecH264 => 'H.264 优先';

  @override
  String get settingsScreenShareDegradation => '弱网降级策略';

  @override
  String get settingsScreenShareDegradationResolution => '保持清晰度';

  @override
  String get settingsScreenShareDegradationFramerate => '保持流畅度';

  @override
  String get clientTypeBot => '机器人';

  @override
  String get clientTypeAiAssistant => 'AI 助手';

  @override
  String get clientTypeFlSpeak => 'FlSpeak 客户端';

  @override
  String get clientTypeServerQuery => 'ServerQuery 客户端';

  @override
  String get memberClientSoftware => '客户端';

  @override
  String get settingsLiquidGlass => '液态玻璃';

  @override
  String get settingsLiquidGlassNone => '无';

  @override
  String get settingsLiquidGlassStandard => '标准';

  @override
  String get settingsLiquidGlassUltra => '极致';

  @override
  String get settingsThemeMode => '主题模式';

  @override
  String get settingsPureBlackMode => '纯黑模式';

  @override
  String get settingsPureBlackStandard => '标准';

  @override
  String get settingsPureBlackOn => '纯黑';

  @override
  String get settingsThemeColor => '主题色';

  @override
  String get settingsColorStyle => '配色风格';

  @override
  String get settingsColorStyleVivid => '鲜明';

  @override
  String get settingsColorStyleTinted => '柔彩';

  @override
  String get settingsColorStyleSoft => '柔和';

  @override
  String get settingsColorStyleMonochrome => '单色';

  @override
  String get settingsAddColor => '添加颜色';

  @override
  String get settingsCustomColor => '自定义颜色';

  @override
  String get settingsColorEdit => '编辑';

  @override
  String get settingsColorDelete => '删除';

  @override
  String get settingsColorGrid => '网格';

  @override
  String get settingsColorSpectrum => '光谱';

  @override
  String get settingsColorSliders => '滑块';

  @override
  String get settingsColorHue => '色相';

  @override
  String get settingsColorSaturation => '饱和度';

  @override
  String get settingsColorBrightness => '明度';

  @override
  String get settingsColorHex => '十六进制';

  @override
  String get settingsReset => '重置';

  @override
  String get settingsResetThemeColorsTip => '重置默认主题色？';

  @override
  String settingsDeleteColorTip(String color) {
    return '删除颜色 $color？';
  }

  @override
  String get settingsBottomBar => '底部导航栏';

  @override
  String get settingsBottomBarFloating => '悬浮';

  @override
  String get settingsBottomBarDocked => '停靠';

  @override
  String get settingsFontFamily => '字体';

  @override
  String get settingsFontDefault => '默认';

  @override
  String get settingsInstalledFonts => '已安装字体';

  @override
  String get settingsFontSearch => '搜索字体';

  @override
  String get settingsFontNoResults => '未找到匹配的字体';

  @override
  String get settingsTextScale => '字体大小';

  @override
  String get settingsTextScaleSystem => '跟随系统';

  @override
  String get settingsTextScaleCustom => '自定义';

  @override
  String get settingsTextScalePreview => '预览当前文字大小';

  @override
  String get navWorkspace => '工作区';

  @override
  String get pressBackAgainToExit => '再按一次返回退出应用';

  @override
  String get voiceHoldToTalk => '按住说话';

  @override
  String get voiceTalking => '正在说话…';

  @override
  String get chatSwitchToText => '切换到文字输入';

  @override
  String get chatSwitchToVoice => '切换到语音控制';

  @override
  String get sessionNotificationChannelName => '语音会话';

  @override
  String sessionNotificationTitle(String server, String channel) {
    return '$server · $channel';
  }

  @override
  String get sessionNotificationStatusInVoice => '语音中';

  @override
  String get sessionNotificationStatusMuted => '已静音';

  @override
  String get sessionNotificationStatusDeafened => '已关闭扬声器';

  @override
  String get sessionNotificationStatusSharingScreen => '正在共享屏幕';

  @override
  String get sessionNotificationStatusReconnecting => '正在重连…';

  @override
  String sessionNotificationStatusCombined(String primary, String secondary) {
    return '$primary · $secondary';
  }

  @override
  String get sessionNotificationDisconnect => '断开连接';

  @override
  String get settingsCloseToTray => '关闭至托盘';

  @override
  String get settingsShowServerQueryClients => '显示 ServerQuery 客户端';

  @override
  String get trayShowWindow => '显示 FlSpeak';

  @override
  String get trayMuteMic => '关闭麦克风';

  @override
  String get trayUnmuteMic => '开启麦克风';

  @override
  String get trayMuteSpeaker => '关闭扬声器';

  @override
  String get trayUnmuteSpeaker => '开启扬声器';

  @override
  String get traySetAway => '标记离开';

  @override
  String get trayUnsetAway => '取消离开';

  @override
  String get trayQuit => '退出';

  @override
  String get serverConnectionOptions => '连接选项';

  @override
  String get serverPasswordLabel => '服务器密码';

  @override
  String get serverPasswordHint => '选填';

  @override
  String get serverDefaultChannelLabel => '默认频道';

  @override
  String get serverDefaultChannelHint => '频道名称或路径';

  @override
  String get serverUseCurrentChannel => '使用当前频道';

  @override
  String get serverDefaultChannelPasswordLabel => '默认频道密码';

  @override
  String get serverSecretSavedPlaceholder => '已保存';

  @override
  String get serverSecretClear => '清除';

  @override
  String get serverPasswordTitle => '服务器密码';

  @override
  String get serverPasswordWrong => '需要服务器密码或密码错误';

  @override
  String get serverDefaultChannelPasswordTitle => '默认频道密码';

  @override
  String get serverPasswordSaveOption => '保存此服务器密码';

  @override
  String get serverDefaultChannelPasswordSaveOption => '保存默认频道密码';

  @override
  String get serverSkipDefaultChannel => '跳过默认频道';

  @override
  String get serverConnectAction => '连接';

  @override
  String get privilegeKeyMenu => '使用权限密钥';

  @override
  String get privilegeKeyTitle => '使用权限密钥';

  @override
  String get privilegeKeyLabel => '权限密钥';

  @override
  String get privilegeKeyRequired => '请输入权限密钥';

  @override
  String get privilegeKeyRedeem => '兑换';

  @override
  String get privilegeKeyInvalid => '权限密钥无效或已被使用';

  @override
  String get privilegeKeyPermissionDenied => '无权使用权限密钥';

  @override
  String get privilegeKeySuccess => '已兑换权限密钥';

  @override
  String get secretsLockedNotice => '无法解锁已保存的服务器凭据';

  @override
  String get secretsLockedHint => '重置本地凭据库后才能保存新密码';

  @override
  String get secretsResetAction => '重置凭据库';

  @override
  String get secretsResetTitle => '重置本地凭据库';

  @override
  String get secretsResetWarning => '将清空已保存的服务器密码与密钥。';

  @override
  String get secretsResetConfirm => '重置';

  @override
  String get secretsResetSuccess => '已重置本地凭据库';

  @override
  String get memberStatusPrioritySpeaker => '优先发言人';

  @override
  String chatTyping(String name) {
    return '$name 正在输入…';
  }

  @override
  String get fileAlreadyExists => '同名文件或目录已存在';

  @override
  String get fileNotFound => '文件或目录不存在';

  @override
  String get filePermissionDenied => '没有执行该文件操作的权限';

  @override
  String get fileQuotaExceeded => '文件传输超出配额限制';

  @override
  String get fileInvalidPath => '文件或目录名称无效';

  @override
  String get fileOperationUnsupported => '当前服务器不支持该操作';

  @override
  String get fileTransferCancelled => '已取消传输';

  @override
  String get fileUpload => '上传文件';

  @override
  String get fileUploadSuccess => '文件已上传';

  @override
  String get fileUploadFailed => '文件上传失败，请重试';

  @override
  String get fileDropHint => '松开上传文件';

  @override
  String fileDropDirectoriesUnsupported(int count) {
    return '暂不支持拖拽目录，已跳过 $count 项';
  }

  @override
  String fileDropInvalidSkipped(int count) {
    return '已跳过 $count 个无法读取的项目';
  }

  @override
  String get fileOverwriteTitle => '覆盖已有文件？';

  @override
  String fileOverwriteBody(String name) {
    return '当前目录已存在“$name”。';
  }

  @override
  String get fileOverwriteConfirm => '覆盖';

  @override
  String get fileTransferCancel => '取消传输';

  @override
  String get fileNewFolder => '新建目录';

  @override
  String get fileNewFolderTitle => '新建目录';

  @override
  String get fileNewFolderHint => '目录名称';

  @override
  String get fileNewFolderConfirm => '创建';

  @override
  String get fileNewFolderUnsupported => '当前服务器不支持新建目录';

  @override
  String get fileRename => '重命名';

  @override
  String get fileRenameTitle => '重命名';

  @override
  String get fileRenameHint => '新名称';

  @override
  String get fileRenameConfirm => '重命名';

  @override
  String get fileDelete => '删除';

  @override
  String fileDeleteTitle(String name) {
    return '删除“$name”？';
  }

  @override
  String get fileDeleteBody => '删除后无法恢复。';

  @override
  String fileDeleteDirBody(int count, String size) {
    return '包含 $count 个文件（共 $size），删除后无法恢复。';
  }

  @override
  String get fileDeleteConfirm => '删除';

  @override
  String fileBatchPartialFailure(int succeeded, int failed) {
    return '已完成 $succeeded 项，失败 $failed 项';
  }

  @override
  String fileBatchCancelled(int succeeded) {
    return '已取消，已完成 $succeeded 项';
  }

  @override
  String get fileMoreActions => '更多操作';

  @override
  String get imageUploadModeTsServer => '服务器文件';

  @override
  String get imageUploadModeHttpPut => '自定义图床';

  @override
  String get chatImageTsChannelOnly => '仅当前频道支持服务器文件发图，请切换为自定义图床';

  @override
  String get chatImageChannelLocked => '需先在频道文件中解锁以查看图片';

  @override
  String get chatImageChannelUnavailable => '图片仅可在原频道查看';

  @override
  String get chatExternalImageTapToLoad => '点击加载外部图片';

  @override
  String get chatExternalImageConfirmTitle => '加载外部图片';

  @override
  String get chatExternalImageConfirmLoad => '加载图片';

  @override
  String get chatExternalImageCopyLink => '复制链接';

  @override
  String get streamViewersTitle => '观看成员';

  @override
  String get streamViewersEmpty => '暂无观看成员';

  @override
  String get streamViewerKick => '移出观看';

  @override
  String get streamQualityStats => '流质量信息';

  @override
  String get streamQualityStatsShow => '显示流质量信息';

  @override
  String get streamQualityStatsHide => '隐藏流质量信息';

  @override
  String get streamQualityResolution => '分辨率';

  @override
  String get streamQualityFps => '帧率';

  @override
  String get streamQualityBitrate => '码率';

  @override
  String get streamQualityPacketLoss => '丢包率';

  @override
  String get streamQualityCodec => '编码';

  @override
  String get mediaSaveImage => '保存图片';

  @override
  String get mediaSaveSuccess => '图片已保存';

  @override
  String get mediaSaveFailed => '图片保存失败，请重试';

  @override
  String get mediaZoomIn => '放大';

  @override
  String get mediaZoomOut => '缩小';

  @override
  String chatImageStackExpand(int count) {
    return '展开 $count';
  }

  @override
  String get chatImageStackCollapse => '收起';

  @override
  String get memberLocalVolume => '本地音量';

  @override
  String get memberLocalAudio => '本地音频';

  @override
  String get memberLocalVolumeReset => '重置本地音量';

  @override
  String get memberLocalMute => '本地静音';

  @override
  String get memberLocallyMuted => '已本地静音';

  @override
  String get settingsSoundCues => '提示音';

  @override
  String get settingsSoundCuesEnabled => '启用提示音';

  @override
  String get settingsSoundCuesVolume => '提示音音量';

  @override
  String get settingsSoundCuesEvents => '事件';

  @override
  String get settingsSoundCueGroupConnection => '连接状态';

  @override
  String get settingsSoundCueGroupChannel => '频道动态';

  @override
  String get settingsSoundCueGroupPoke => '戳一戳';

  @override
  String get settingsSoundCueGroupDirectMessage => '私信';

  @override
  String get settingsSoundCueGroupMicrophone => '麦克风';

  @override
  String get settingsSoundCueGroupSpeaker => '扬声器';

  @override
  String get settingsSoundCueGroupScreenShare => '屏幕共享';

  @override
  String get settingsSoundCueConnect => '已连接';

  @override
  String get settingsSoundCueDisconnect => '已断开';

  @override
  String get settingsSoundCueChannelJoin => '成员进入频道';

  @override
  String get settingsSoundCueChannelLeave => '成员离开频道';

  @override
  String get settingsSoundCuePoke => '收到戳一戳';

  @override
  String get settingsSoundCueDmReceive => '收到私信';

  @override
  String get settingsSoundCueMicUnmute => '开启麦克风';

  @override
  String get settingsSoundCueMicMute => '关闭麦克风';

  @override
  String get settingsSoundCueSpeakerUnmute => '开启扬声器';

  @override
  String get settingsSoundCueSpeakerMute => '关闭扬声器';

  @override
  String get settingsSoundCueStreamStart => '开始屏幕共享';

  @override
  String get settingsSoundCueStreamJoin => '加入屏幕共享';

  @override
  String get settingsSoundCueStreamStop => '结束屏幕共享';

  @override
  String get settingsSoundCuePreview => '试听';

  @override
  String get settingsSoundCueReplace => '替换';

  @override
  String get settingsSoundCueReset => '恢复默认';

  @override
  String get settingsSoundCueDefault => '默认';

  @override
  String get settingsSoundCueCustom => '自定义';

  @override
  String soundCueTooLarge(String maxSize) {
    return '音频文件超过 $maxSize 上限';
  }

  @override
  String soundCueTooLong(int maxSecs) {
    return '音频时长不能超过 $maxSecs 秒';
  }

  @override
  String get soundCueUnsupportedFormat => '不支持的音频格式或文件无法读取';

  @override
  String get imageUploadModeCloud => '云图床';

  @override
  String get cloudImageCdkLabel => '兑换码';

  @override
  String get cloudImageCdkHint => 'FLS-XXXX-XXXX-XXXX-XXXX';

  @override
  String get cloudImageCdkRequired => '云图床未填写兑换码，点击前往设置';

  @override
  String get cloudImageCdkMissingGuide => '尚未填写兑换码，填写后即可使用云图床';

  @override
  String get cloudImageGetCode => '获取兑换码';

  @override
  String get cloudImageErrorInvalid => '兑换码无效';

  @override
  String get cloudImageErrorExpired => '兑换码已过期';

  @override
  String get cloudImageErrorBlocked => '兑换码已停用';

  @override
  String get cloudImageErrorQuotaExceeded => '云图床本月额度已用完，点击查看';

  @override
  String cloudImageErrorQuotaExceededWithReset(String date) {
    return '云图床本月额度已用完（$date 重置），点击查看';
  }

  @override
  String get cloudImageErrorDailyIpLimit => '该兑换码今日共享设备已达上限，明日重置，点击查看';

  @override
  String get cloudImageErrorContentBlocked => '该图片未通过安全检查，无法上传';

  @override
  String cloudImageQuotaLowWarning(String remaining) {
    return '云图床本月剩余额度不足 15%（剩余 $remaining），点击查看';
  }

  @override
  String get cloudImageStatusActive => '有效';

  @override
  String get cloudImageStatusExpired => '已过期';

  @override
  String get cloudImageStatusBlocked => '已停用';

  @override
  String get cloudImageStatusQuotaExceeded => '额度已用尽';

  @override
  String get cloudImageStatusDailyIpLimit => '今日设备达上限';

  @override
  String cloudImageDailyDevices(int used, int limit) {
    return '今日设备 $used / $limit';
  }

  @override
  String get cloudImageSharedCodeHint => '共享兑换码可更换为个人兑换码以独享额度';

  @override
  String cloudImageExpiresAt(String date) {
    return '有效期至 $date';
  }

  @override
  String cloudImageQuotaUsage(String used, String total) {
    return '$used / $total';
  }

  @override
  String cloudImageQuotaRemaining(String remaining) {
    return '剩余额度 $remaining';
  }

  @override
  String cloudImageQuotaResetsAt(String date) {
    return '重置于 $date';
  }

  @override
  String get cloudImageQuotaRefresh => '刷新额度';

  @override
  String get cloudImageQuotaUnavailable => '暂时无法查询额度';

  @override
  String get imageUploadService => '服务';

  @override
  String get imageUploadModeLabel => '上传方式';

  @override
  String get imageHostSaved => '图片上传设置已保存';

  @override
  String get cloudImageShowCode => '显示兑换码';

  @override
  String get cloudImageHideCode => '隐藏兑换码';

  @override
  String get cloudImageClearCode => '清除兑换码';

  @override
  String get channelCollapse => '折叠频道';

  @override
  String get channelExpand => '展开频道';

  @override
  String channelUnreadCount(int count) {
    return '$count 条未读消息';
  }

  @override
  String get chatBackToBottom => '回到底部';

  @override
  String chatUnreadBelow(String count) {
    return '$count 条新消息';
  }

  @override
  String get chatSearchMessages => '搜索消息';

  @override
  String get chatSearchHint => '搜索当前会话';

  @override
  String get chatSearchPrevious => '上一条匹配';

  @override
  String get chatSearchNext => '下一条匹配';

  @override
  String chatSearchMatchCount(int current, int total) {
    return '$current / $total';
  }

  @override
  String get chatLoadOlder => '加载更早消息';

  @override
  String get settingsClearChatHistory => '清除聊天记录';

  @override
  String get settingsClearChatHistoryTitle => '清除本地聊天记录？';

  @override
  String get settingsClearChatHistoryBody => '该操作无法恢复。';

  @override
  String get settingsClearChatHistoryConfirm => '清除';

  @override
  String get settingsChatHistoryCleared => '已清除本地聊天记录';

  @override
  String get settingsHotkeyDisconnect => '断开连接';

  @override
  String get settingsHotkeyToggleScreenShare => '开关屏幕共享';

  @override
  String get settingsStorage => '存储';

  @override
  String get settingsStorageDirectories => '目录';

  @override
  String get settingsStorageDataDir => '数据目录';

  @override
  String get settingsStorageCacheDir => '缓存目录';

  @override
  String get settingsStorageLogDir => '日志目录';

  @override
  String get settingsStorageCopyPath => '复制路径';

  @override
  String get settingsStorageLogs => '日志';

  @override
  String get settingsExportLogs => '导出日志';

  @override
  String get settingsLogsExported => '已导出日志';

  @override
  String get settingsExportLogsEmpty => '暂无可导出的日志';

  @override
  String get settingsExportLogsFailed => '导出日志失败';

  @override
  String get settingsStorageCleanup => '清理';

  @override
  String get settingsClearCache => '清理缓存';

  @override
  String get settingsCacheCleared => '已清理缓存';

  @override
  String get errorIdentityStoreLocked => '无法读取身份数据，恢复后再修改';

  @override
  String get errorIdentityNotFound => '未找到该身份';

  @override
  String get errorIdentityCorrupted => '该身份已损坏';

  @override
  String get errorIdentityAlreadyExists => '该身份已存在于本地';

  @override
  String get errorIdentityInUse => '该身份正在连接或重连中，无法删除';

  @override
  String get errorIdentityIsLast => '至少需保留一份本地身份';

  @override
  String get errorIdentityUpgrading => '该身份正在提升安全等级，无法删除';

  @override
  String errorIdentityImportTooLarge(String limit) {
    return '身份文件超过 $limit 上限';
  }

  @override
  String get errorIdentityImportInvalid => '无效或已损坏的 TeamSpeak 3 身份文件';

  @override
  String get errorIdentityImportReadFailed => '无法读取所选身份文件';

  @override
  String get noticeIdentityStoreLocked => '无法读取身份数据，已暂时锁定修改';

  @override
  String get identityStoreLockedBanner => '无法读取身份数据';

  @override
  String get identityStoreLockedHint => '已暂停修改，恢复数据后再操作';

  @override
  String identityActions(String nickname) {
    return '$nickname 的操作';
  }

  @override
  String get identityCreate => '新建身份';

  @override
  String get identityCreateButton => '新建';

  @override
  String get identityCreateAction => '创建';

  @override
  String get identitySetAsActive => '设为激活身份';

  @override
  String get identityImportTitle => '导入身份';

  @override
  String get identityImportAction => '导入';

  @override
  String identityImportDuplicate(String nickname) {
    return '已存在相同身份“$nickname”';
  }

  @override
  String get identityImportSwitchExisting => '切换至已有身份';

  @override
  String get identityImportPickFailed => '无法选择身份文件';

  @override
  String get identityDetailsShow => '展开详情';

  @override
  String get identityDetailsHide => '收起详情';

  @override
  String get identitySecurityLevel => '安全等级';

  @override
  String get identityTs3Uid => 'TS3 UID';

  @override
  String get identityTs6Uid => 'TS6 UID';

  @override
  String get identityDelete => '删除身份';

  @override
  String identityDeleteTitle(String nickname) {
    return '删除“$nickname”？';
  }

  @override
  String get identityDeleteBody => '删除后无法恢复。';

  @override
  String identityDeleteBodyWithServers(int count) {
    return '删除后无法恢复，$count 台绑定服务器将改为跟随激活身份。';
  }

  @override
  String get identityDeleteConfirm => '删除';

  @override
  String get identityDeleted => '已删除身份';

  @override
  String get identityCreated => '已创建身份';

  @override
  String get identityImported => '已导入身份';

  @override
  String get serverIdentityLabel => '身份';

  @override
  String get serverIdentityFollowActive => '跟随激活身份';

  @override
  String get serverIdentityUnavailable => '已绑定身份不可用';

  @override
  String get memberWebPanel => '外部面板';

  @override
  String get webPanelOpenAction => '打开面板';

  @override
  String get webPanelConfirmTitle => '打开外部面板';

  @override
  String get webPanelConfirmOpen => '打开';

  @override
  String get webPanelUnavailable => '未获取到面板地址';

  @override
  String get webPanelOpenFailed => '无法打开外部面板，请重试';
}
