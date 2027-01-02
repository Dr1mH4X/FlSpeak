// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'FlSpeak';

  @override
  String get appName => 'FlSpeak';

  @override
  String get homeTitle => 'Home';

  @override
  String get sidebarCollapse => 'Collapse sidebar';

  @override
  String get sidebarExpand => 'Expand sidebar';

  @override
  String get windowPin => 'Pin';

  @override
  String get windowUnpin => 'Unpin';

  @override
  String get windowMinimize => 'Minimize';

  @override
  String get windowMaximize => 'Maximize';

  @override
  String get windowRestore => 'Restore';

  @override
  String get commonClose => 'Close';

  @override
  String get commonCancel => 'Cancel';

  @override
  String get commonDone => 'Done';

  @override
  String get commonCopy => 'Copy';

  @override
  String get commonCopied => 'Copied';

  @override
  String get loggingUnavailable => 'File logging is unavailable';

  @override
  String get commonRetry => 'Retry';

  @override
  String get connectAddressLabel => 'Server address';

  @override
  String get connectAddressHint => 'ts.example.com';

  @override
  String get connectNicknameLabel => 'Nickname';

  @override
  String nicknameInvalidLength(int min, int max) {
    return 'Nickname must be $min–$max characters';
  }

  @override
  String get serverLabelField => 'Label (optional)';

  @override
  String get serverLabelHint => 'For example: Photo club';

  @override
  String get serverAdd => 'Add server';

  @override
  String get serverRemove => 'Remove';

  @override
  String get serverRemoveFromList => 'Remove from list';

  @override
  String get serverRemoveTitle => 'Remove server?';

  @override
  String serverRemoveBody(String label) {
    return '“$label” will be removed from the list; local chat history stays.';
  }

  @override
  String get serverAddAndConnect => 'Add & connect';

  @override
  String get serverAddAndConnecting => 'Adding…';

  @override
  String get serverAddressRequired => 'Enter a server address.';

  @override
  String get serverInvalidAddress => 'Invalid server address.';

  @override
  String get serverDisconnect => 'Disconnect';

  @override
  String get serverEmptyTitle => 'No servers yet';

  @override
  String get serverEmptyAction => 'Add your first server';

  @override
  String get serversTitle => 'Servers';

  @override
  String get sessionConnected => 'Connected';

  @override
  String get sessionConnecting => 'Connecting…';

  @override
  String get sessionLastConnectedNever => 'Never connected';

  @override
  String get sessionLastConnectedJustNow => 'Just now';

  @override
  String sessionLastConnectedMinutes(int count) {
    return '$count min ago';
  }

  @override
  String sessionLastConnectedHours(int count) {
    return '$count h ago';
  }

  @override
  String get sessionLastConnectedYesterday => 'Yesterday';

  @override
  String sessionLastConnectedDays(int count) {
    return '$count days ago';
  }

  @override
  String get workspaceReturn => 'Back to workspace';

  @override
  String get identityCurrent => 'Current identity';

  @override
  String get identityManage => 'Manage identity';

  @override
  String get identityTitle => 'Identity';

  @override
  String get identityRename => 'Rename';

  @override
  String get identitySave => 'Save';

  @override
  String get identityCancel => 'Cancel';

  @override
  String identityUpgrading(int target) {
    return 'Upgrading identity level to $target…';
  }

  @override
  String identityUpgraded(int level) {
    return 'Identity upgraded to level $level; reconnecting…';
  }

  @override
  String get avatarManage => 'Manage avatar';

  @override
  String get avatarTitle => 'Avatar';

  @override
  String get avatarChoose => 'Choose image';

  @override
  String get avatarDelete => 'Delete avatar';

  @override
  String get avatarTooLarge => 'The selected image is too large';

  @override
  String avatarTooLargeWithLimit(String limit) {
    return 'The selected image is too large; the limit is $limit';
  }

  @override
  String get avatarPermissionDenied =>
      'You cannot change your avatar on this server';

  @override
  String get avatarUnsupportedFormat =>
      'Choose a PNG, JPEG, GIF, or WebP image';

  @override
  String get avatarUnavailable => 'The avatar could not be updated; try again';

  @override
  String get avatarRequiresConnection =>
      'Connect to a server to manage your avatar';

  @override
  String get workspaceDropped => 'Disconnected';

  @override
  String get workspaceRetrying => 'Retrying…';

  @override
  String get workspaceNoChannels => 'This server has no channels yet.';

  @override
  String get workspaceOpenMenu => 'Open channel menu';

  @override
  String get channelPasswordProtected => 'Channel password required';

  @override
  String get channelJoinMenu => 'Join channel';

  @override
  String get channelPaneResize => 'Resize channel pane';

  @override
  String get streamViewerResize => 'Resize screen share height';

  @override
  String get voiceMute => 'Mute';

  @override
  String get voiceUnmute => 'Unmute';

  @override
  String get voiceDeafen => 'Deafen';

  @override
  String get voiceUndeafen => 'Undeafen';

  @override
  String get memberMicMuted => 'Microphone muted';

  @override
  String get memberSpeakerMuted => 'Speaker muted';

  @override
  String get memberNoMicHardware => 'No microphone';

  @override
  String get memberNoSpeakerHardware => 'No speaker';

  @override
  String get memberOutputOnlyMuted => 'Sound muted';

  @override
  String get memberAway => 'Away';

  @override
  String memberAwayWith(Object message) {
    return 'Away: $message';
  }

  @override
  String get memberSpeaking => 'Speaking';

  @override
  String get voiceAway => 'Set away';

  @override
  String get voiceUnaway => 'Unset away';

  @override
  String get voiceMicUnavailable => 'Microphone unavailable';

  @override
  String get voiceSpeakerUnavailable => 'Speaker unavailable';

  @override
  String get voiceMicPermissionDenied =>
      'Microphone permission denied; listening only';

  @override
  String get voiceMicPermissionSettings =>
      'Enable microphone permission in system settings';

  @override
  String voiceReconnectingAttempt(int attempt) {
    return 'Reconnecting (attempt $attempt)…';
  }

  @override
  String get chatTabMessages => 'Messages';

  @override
  String get chatTabMedia => 'Media';

  @override
  String chatComposerHintTo(String target) {
    return 'Message $target';
  }

  @override
  String get chatSend => 'Send';

  @override
  String get chatScopeTitle => 'Send to';

  @override
  String get chatScopeChannel => 'This channel';

  @override
  String get chatScopeServer => 'Whole server';

  @override
  String get chatScopeDirect => 'Direct';

  @override
  String get chatServerTitle => 'Server messages';

  @override
  String get chatScopeUnread => 'Send to, unread messages';

  @override
  String get chatUnread => 'Unread messages';

  @override
  String get chatUnsupportedImage => 'Unsupported image format';

  @override
  String get chatImageLoading => 'Loading image…';

  @override
  String get chatImageLoadFailed => 'Image failed to load';

  @override
  String get chatTs6Attachment => 'TS6 official attachment';

  @override
  String get chatTs6AttachmentPolicy => 'This attachment cannot be downloaded.';

  @override
  String get chatDirectTag => 'Direct';

  @override
  String get mediaEmpty => 'No images in this channel';

  @override
  String get mediaViewerTitle => 'Media viewer';

  @override
  String get mediaPrevious => 'Previous';

  @override
  String get mediaNext => 'Next';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsSectionCall => 'Call';

  @override
  String get settingsSectionPreferences => 'Preferences';

  @override
  String get settingsSectionData => 'Data';

  @override
  String get settingsSectionOther => 'Other';

  @override
  String get settingsVoice => 'Voice';

  @override
  String get settingsAbout => 'About';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsLanguageSystem => 'System';

  @override
  String get settingsTheme => 'Appearance';

  @override
  String get settingsThemeSystem => 'System';

  @override
  String get settingsThemeLight => 'Light';

  @override
  String get settingsThemeDark => 'Dark';

  @override
  String get settingsVoiceMicrophone => 'Microphone';

  @override
  String get settingsVoiceDevices => 'Devices';

  @override
  String get settingsVoiceDisplay => 'Display';

  @override
  String get settingsPttMode => 'Push to talk';

  @override
  String get settingsPttHotkey => 'Push-to-talk hotkey';

  @override
  String get settingsHotkeys => 'Hotkeys';

  @override
  String get settingsHotkeysSection => 'Hotkeys';

  @override
  String get settingsHotkeyToggleMic => 'Toggle microphone';

  @override
  String get settingsHotkeyToggleSpeaker => 'Toggle speaker';

  @override
  String get settingsHotkeyPushToTalk => 'Push to talk';

  @override
  String get settingsHotkeyToggleAway => 'Toggle away status';

  @override
  String get settingsHotkeyToggleVoiceMode => 'Toggle voice mode';

  @override
  String get settingsHotkeyRecordConflict => 'Shortcut already in use.';

  @override
  String get settingsHotkeyRecordModifierOnly => 'Include a non-modifier key.';

  @override
  String get settingsHotkeyRecordModifierNotAllowed =>
      'Push to talk supports a single key only.';

  @override
  String get settingsHotkeyRecordUnsupported => 'Key not supported.';

  @override
  String get settingsMicHotkey => 'Microphone hotkey';

  @override
  String get settingsPttHotkeyNone => 'Not set';

  @override
  String get settingsPttHotkeyRecordTitle => 'Record hotkey';

  @override
  String get settingsPttHotkeyRecordHint => 'Press any key… (Esc to cancel)';

  @override
  String get settingsPttHotkeyClear => 'Clear';

  @override
  String get settingsPttHotkeyInAppOnly => 'In-app only';

  @override
  String get settingsPttHotkeyPermissionRequired =>
      'Input Monitoring permission required';

  @override
  String get settingsPttHotkeyPortalPermissionRequired =>
      'Global shortcut not authorized';

  @override
  String get settingsPttHotkeyGrantPermission => 'Authorize';

  @override
  String get settingsNoiseSuppression => 'Noise suppression';

  @override
  String get settingsMicGain => 'Microphone gain';

  @override
  String get settingsMicGainReset => 'Reset microphone gain';

  @override
  String get settingsMicTest => 'Test microphone';

  @override
  String get settingsMicTestStart => 'Start test';

  @override
  String get settingsMicTestStop => 'Stop';

  @override
  String get micTestAwayMessage => 'Testing microphone';

  @override
  String get settingsInputDevice => 'Microphone';

  @override
  String get settingsOutputDevice => 'Speaker';

  @override
  String get settingsVoiceMeter => 'Audio display';

  @override
  String get settingsVoiceMeterMic => 'Outgoing audio';

  @override
  String get settingsVoiceMeterReceived => 'Received audio';

  @override
  String get settingsDeviceDefault => 'System default';

  @override
  String get settingsAudioUnavailable => 'Audio devices unavailable';

  @override
  String get settingsAudioLoading => 'Reading audio devices…';

  @override
  String get settingsAutoCheckUpdate => 'Auto check updates';

  @override
  String get settingsLogLevel => 'Log level';

  @override
  String connectGreetingMorning(String name) {
    return 'Good morning, $name';
  }

  @override
  String connectGreetingAfternoon(String name) {
    return 'Good afternoon, $name';
  }

  @override
  String connectGreetingEvening(String name) {
    return 'Good evening, $name';
  }

  @override
  String connectGreetingLateNight(String name) {
    return 'It\'s late, $name';
  }

  @override
  String get connectGreetingHello => 'Hello';

  @override
  String get connectGreetingWelcomeBack => 'Welcome back';

  @override
  String get connectPromptWhere => 'Where to chat today?';

  @override
  String get connectPromptDoing => 'What are we doing today?';

  @override
  String get connectPromptHopIn => 'Ready to hop in?';

  @override
  String get serverSearchLabel => 'Search servers';

  @override
  String get serverSearchEmpty => 'No matching servers';

  @override
  String get membersTitle => 'Channel members';

  @override
  String get memberDetails => 'User details';

  @override
  String get memberNickname => 'Nickname';

  @override
  String get memberUid => 'Unique ID';

  @override
  String get memberChannel => 'Channel';

  @override
  String get memberGroups => 'Groups';

  @override
  String get memberUnavailable => 'This user is offline';

  @override
  String get serverEdit => 'Edit server';

  @override
  String get commonSave => 'Save';

  @override
  String get serverSaving => 'Saving…';

  @override
  String get networkStatus => 'Network status';

  @override
  String get networkMeasuring => 'Checking network';

  @override
  String get networkDegraded => 'Unstable network';

  @override
  String get networkPoor => 'Poor network quality';

  @override
  String get networkPing => 'Ping';

  @override
  String get networkJitter => 'Jitter';

  @override
  String get networkLossIn => 'Loss in';

  @override
  String get networkLossOut => 'Loss out';

  @override
  String get networkUnavailable => 'Unavailable';

  @override
  String networkMilliseconds(String value) {
    return '$value ms';
  }

  @override
  String get voiceConnected => 'Voice connected';

  @override
  String get memberListening => 'In this channel';

  @override
  String get appearancePreview => 'Appearance';

  @override
  String get serverIconTitle => 'Choose server icon';

  @override
  String get serverIconChange => 'Change icon';

  @override
  String get serverIconAuto => 'Server icon';

  @override
  String get serverIconCommunity => 'Community';

  @override
  String get serverIconGaming => 'Gaming';

  @override
  String get serverIconMusic => 'Music';

  @override
  String get serverIconWork => 'Work';

  @override
  String get serverIconTerminal => 'Terminal';

  @override
  String get serverIconFavorite => 'Favorite';

  @override
  String get serverIconPlanet => 'Planet';

  @override
  String get serverIconCoffee => 'Coffee';

  @override
  String get serverIconRocket => 'Rocket';

  @override
  String get serverIconScience => 'Explore';

  @override
  String get channelIconRetry => 'Retry channel icon';

  @override
  String get chatRecipientUnavailable => 'Recipient is offline';

  @override
  String get chatChannelUnavailable =>
      'Join this channel before sending a message';

  @override
  String get chatDirectAction => 'Direct message';

  @override
  String get pokeAction => 'Poke';

  @override
  String get pokeMessage => 'Message';

  @override
  String pokeTitle(String name) {
    return 'Poke $name';
  }

  @override
  String pokeSent(String name) {
    return 'Poked $name';
  }

  @override
  String pokeReceived(String name, String message) {
    return '$name poked you: $message';
  }

  @override
  String pokeReceivedEmpty(String name) {
    return '$name poked you';
  }

  @override
  String memberActions(String name) {
    return 'Actions for $name';
  }

  @override
  String get chatDestinationChanged =>
      'Destination changed; confirm and try again';

  @override
  String get chatImageTooLarge => 'Images must be no larger than 20 MiB';

  @override
  String chatImageTooLargeWithLimit(String limit) {
    return 'Images must be no larger than $limit';
  }

  @override
  String get chatImageUnsupportedFormat =>
      'Choose a PNG, JPEG, GIF, or WebP image';

  @override
  String get chatImageInputFailed =>
      'Could not read the image; please choose it again';

  @override
  String get chatAttachImage => 'Attach image';

  @override
  String get chatRemoveImage => 'Remove image';

  @override
  String get chatQuote => 'Quote';

  @override
  String get chatSelectMessages => 'Select messages';

  @override
  String chatSelectedCount(int count) {
    return '$count selected';
  }

  @override
  String get imageHostTitle => 'Image uploads';

  @override
  String get imageHostRequired =>
      'Configure an image host in Image uploads first';

  @override
  String get imageHostStorageFailed => 'Could not access image upload settings';

  @override
  String get imageHostUploadBase => 'HTTP PUT upload base URL';

  @override
  String get imageHostPublicBase => 'Public image base URL';

  @override
  String get imageHostToken => 'Bearer token (optional)';

  @override
  String get imageHostRemove => 'Clear configuration';

  @override
  String get imageHostSave => 'Save';

  @override
  String get imageHostErrorInvalid => 'The image host address is invalid';

  @override
  String get imageHostErrorBlocked => 'The image host address is blocked';

  @override
  String get imageHostErrorConnection => 'Could not connect to the image host';

  @override
  String get imageHostErrorInternal => 'The image host operation failed';

  @override
  String get imageHostUploadHint => 'https://upload.example.com/images/';

  @override
  String get imageHostPublicHint => 'https://images.example.com/';

  @override
  String get channelPasswordTitle => 'Channel password required';

  @override
  String get channelPasswordLabel => 'Channel password';

  @override
  String get channelPasswordWrong => 'Incorrect password; try again';

  @override
  String get memberPermissions => 'Manage permissions';

  @override
  String get permissionsUnavailable => 'Permissions are unavailable';

  @override
  String get serverGroups => 'Server groups';

  @override
  String get channelGroups => 'Channel groups';

  @override
  String get groupInherited => 'Inherited';

  @override
  String groupInheritedFrom(String channel) {
    return 'Inherited from $channel';
  }

  @override
  String get groupActionUnavailable => 'This group cannot be modified';

  @override
  String get chatTabFiles => 'Files';

  @override
  String get chatTabDetails => 'Details';

  @override
  String get fileParent => 'Parent folder';

  @override
  String get fileDownload => 'Download file';

  @override
  String get fileUnlock => 'Open';

  @override
  String get fileListEmpty => 'This channel has no files';

  @override
  String get fileDownloadFailed =>
      'Could not download or save the file; try again';

  @override
  String get fileDownloadSaved => 'File saved';

  @override
  String get noticeVoiceInputUnavailable => 'Microphone input is unavailable';

  @override
  String get noticeVoiceOutputUnavailable => 'Audio output is unavailable';

  @override
  String get noticeVoiceCodecUnavailable => 'Could not read the channel codec';

  @override
  String get noticeVoiceCodecUnsupported =>
      'The channel codec is not supported';

  @override
  String get noticeVoiceCaptureFailed => 'Audio capture failed';

  @override
  String get noticeVoicePlaybackFailed => 'Audio playback failed';

  @override
  String get noticeVoiceCodecFailed => 'The audio codec failed';

  @override
  String get noticeVoiceSyncFailed =>
      'Voice state sync failed; it will retry automatically';

  @override
  String get noticeHotkeyInAppOnly =>
      'Global hotkey unavailable; working in-app only';

  @override
  String get noticePttHotkeyPermissionDenied =>
      'Global hotkey requires Input Monitoring permission; working in-app only';

  @override
  String get noticePttHotkeyPortalPermissionDenied =>
      'Global shortcut unauthorized; reset in System Settings';

  @override
  String get noticeConnectionLost => 'Connection lost';

  @override
  String get noticeKicked => 'You were removed from the server';

  @override
  String get noticeKickedChannel => 'You were kicked from the channel';

  @override
  String noticeKickedChannelWithReason(String reason) {
    return 'You were kicked from the channel: $reason';
  }

  @override
  String noticeKickedServerWithReason(String reason) {
    return 'You were kicked from the server: $reason';
  }

  @override
  String get noticeBanned => 'You were banned from the server';

  @override
  String noticeBannedWithReason(String reason) {
    return 'You were banned from the server: $reason';
  }

  @override
  String get noticeFloodBanned =>
      'Too many connection attempts, temporarily rate-limited by the server; try again in a few minutes';

  @override
  String noticeFloodBannedWithDuration(String duration) {
    return 'Too many connection attempts, temporarily rate-limited by the server; try again in $duration';
  }

  @override
  String get noticeBanPermanent => 'permanent';

  @override
  String noticeBanDurationSeconds(int count) {
    return '$count s';
  }

  @override
  String noticeBanDurationMinutes(int count) {
    return '$count min';
  }

  @override
  String noticeBanDurationHours(int count) {
    return '$count h';
  }

  @override
  String noticeBanDurationDays(int count) {
    return '$count d';
  }

  @override
  String get noticeConnectFailed => 'Could not connect to the server';

  @override
  String get noticeConnectTimeout => 'The connection timed out';

  @override
  String get noticeConnectDenied => 'The server refused the connection';

  @override
  String get noticeInvalidParameterSize =>
      'Nickname or parameter length was rejected by the server; use 3–30 characters';

  @override
  String get noticeReconnectExhausted => 'Reconnect attempts exhausted';

  @override
  String get noticeIdentityReadFailed => 'Could not read the identity';

  @override
  String get noticeIdentityUpgradeFailed => 'Identity upgrade failed';

  @override
  String get noticeIdentityThreadFailed =>
      'Could not start the identity upgrade';

  @override
  String get noticeHistoryWriteFailed => 'Could not save message history';

  @override
  String get noticeHistoryCompactFailed => 'Could not compact message history';

  @override
  String get noticeSettingsLoadFailed => 'Could not load settings';

  @override
  String get noticeActorStartFailed => 'Could not start the connection service';

  @override
  String get noticeScreenShareAudioEchoWarning =>
      'System audio may include channel voice and cause echo';

  @override
  String get noticeScreenShareWindowAudioUnavailable =>
      'Could not capture this window\'s audio; sharing video only';

  @override
  String get noticeScreenShareAudioEnded =>
      'Shared audio stopped; continuing with video only';

  @override
  String get noticeScreenShareUnsupported =>
      'This server does not support screen sharing';

  @override
  String get noticeUnknown => 'The operation failed';

  @override
  String get errorInvalidAddress => 'The server address is invalid';

  @override
  String get errorBlockedAddress => 'This address is blocked';

  @override
  String get errorConnectionFailed => 'Could not connect to the server';

  @override
  String get errorInternal => 'An internal error occurred';

  @override
  String get errorPermissionDenied => 'Permission denied';

  @override
  String get fileConnectionChanged =>
      'Connection changed; start the download again';

  @override
  String get fileCleanupFailed =>
      'Temporary download files could not be removed';

  @override
  String get kickChannel => 'Kick from channel';

  @override
  String get kickServer => 'Kick from server';

  @override
  String kickChannelConfirm(String nickname) {
    return 'Remove $nickname from their current channel? They will return to the server’s default channel.';
  }

  @override
  String kickServerConfirm(String nickname) {
    return 'Kick $nickname from the server? This does not ban them.';
  }

  @override
  String get kickReason => 'Reason (optional)';

  @override
  String get kickConfirm => 'Confirm kick';

  @override
  String kickSent(String nickname) {
    return 'Kicked $nickname';
  }

  @override
  String get kickTargetUnavailable =>
      'The member is offline or has changed channel; select them again';

  @override
  String get kickConnectionChanged => 'Connection changed. Try again.';

  @override
  String get channelDetails => 'Channel details';

  @override
  String get channelDescription => 'Channel description';

  @override
  String get channelDescriptionEmpty => 'No description for this channel';

  @override
  String get channelDescriptionFailed => 'Failed to load channel description';

  @override
  String get aboutSubtitle =>
      'Yet another teamspeak client, multi-platform and open-source.';

  @override
  String get aboutSourceAndFeedback => 'Project & Source';

  @override
  String get aboutWebsite => 'Project Website';

  @override
  String get aboutWebsiteAction => 'Visit';

  @override
  String get aboutSourceCode => 'Source Code';

  @override
  String get aboutIssueTracker => 'Issue Tracker';

  @override
  String updateAvailableBadge(String version) {
    return 'New version $version available';
  }

  @override
  String get updateCheck => 'Check for updates';

  @override
  String get updateDiscoverNewVersion => 'New version available';

  @override
  String get updateUpToDate => 'Already up to date';

  @override
  String get updateGoDownload => 'Download';

  @override
  String get updateNoLongerRemind => 'Don\'t remind again';

  @override
  String get updateCheckFailed =>
      'Failed to check for updates; try again later';

  @override
  String get aboutLicense => 'License';

  @override
  String get aboutOpenSourceNotices => 'Open-Source Notices';

  @override
  String get aboutOpenSourceNoticesFailed =>
      'Failed to load open-source notices';

  @override
  String get aboutCopySuccess => 'Link copied to clipboard';

  @override
  String get streamSharing => 'Sharing screen';

  @override
  String get streamWatch => 'Watch';

  @override
  String streamWatchMember(String name) {
    return 'Watch $name\'s screen share';
  }

  @override
  String get streamWatchScreen => 'Watch screen share';

  @override
  String get streamWatching => 'Watching';

  @override
  String get streamStopWatching => 'Close stream';

  @override
  String get streamConnecting => 'Connecting to stream…';

  @override
  String get streamMute => 'Mute stream';

  @override
  String get streamUnmute => 'Unmute stream';

  @override
  String get streamVolume => 'Stream volume';

  @override
  String get streamExpand => 'Expand stream';

  @override
  String get streamCollapse => 'Collapse stream';

  @override
  String get streamFullscreen => 'Enter fullscreen';

  @override
  String get streamExitFullscreen => 'Exit fullscreen';

  @override
  String get streamWindowFullscreen => 'Window fullscreen';

  @override
  String get streamExitWindowFullscreen => 'Exit window fullscreen';

  @override
  String get streamEndedStopped => 'Screen share has ended';

  @override
  String get streamEndedRejected => 'Watch request was declined';

  @override
  String get streamEndedRemoved => 'Removed from screen share';

  @override
  String get streamNegotiationFailed =>
      'Screen share connection failed; try again';

  @override
  String get streamStartShare => 'Share screen';

  @override
  String get streamStopShare => 'Stop sharing';

  @override
  String get streamPublishing => 'Sharing';

  @override
  String streamViewerCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count viewers',
      one: '1 viewer',
      zero: '0 viewers',
    );
    return '$_temp0';
  }

  @override
  String get streamPreviewShow => 'Show local preview';

  @override
  String get streamPreviewHide => 'Hide local preview';

  @override
  String get streamPublishFailed =>
      'Could not start screen share; check screen recording permissions and try again';

  @override
  String get streamPickerTitle => 'Share your screen';

  @override
  String get streamPickerScreens => 'Screens';

  @override
  String get streamPickerWindows => 'Windows';

  @override
  String get streamPickerRefresh => 'Refresh sources';

  @override
  String get streamPickerLoadFailed =>
      'Could not load screens and windows; check screen recording permissions and try again';

  @override
  String get streamPickerEmpty => 'No shareable screens or windows found';

  @override
  String get streamPickerResolution => 'Resolution';

  @override
  String get streamPickerFrameRate => 'Frame rate';

  @override
  String get streamPickerShareAudio => 'Share audio';

  @override
  String get streamPickerAudioScopeWindow => 'Only this window\'s audio';

  @override
  String get streamPickerAudioScopeSystem => 'System audio';

  @override
  String get streamPickerAudioScopeSystemWithEcho =>
      'System audio (may include channel voice)';

  @override
  String get streamPickerWindowAudioUnsupportedSession =>
      'Current desktop session does not support window audio';

  @override
  String get streamPickerWindowAudioUnsupportedSystem =>
      'Current system does not support window audio';

  @override
  String get streamPickerScreenAudioUnsupportedSystem =>
      'Current system does not support system audio';

  @override
  String get streamPickerStart => 'Start sharing';

  @override
  String get streamAndroidDefaultSourceName => 'Device screen';

  @override
  String get settingsScreenShare => 'Screen share';

  @override
  String get settingsScreenShareCapture => 'Default capture quality';

  @override
  String get settingsScreenShareResolution => 'Default resolution';

  @override
  String get settingsScreenShareResolution720p => '720p';

  @override
  String get settingsScreenShareResolution1080p => '1080p';

  @override
  String get settingsScreenShareFrameRate => 'Default frame rate';

  @override
  String get settingsScreenShareFrameRate30 => '30 FPS';

  @override
  String get settingsScreenShareFrameRate60 => '60 FPS';

  @override
  String get settingsScreenShareEncoding => 'Encoding & network';

  @override
  String get settingsScreenShareCodec => 'Video codec & hardware acceleration';

  @override
  String get settingsScreenShareCodecVp8 => 'VP8 first';

  @override
  String get settingsScreenShareCodecH264 => 'H.264 first';

  @override
  String get settingsScreenShareDegradation =>
      'Bandwidth degradation preference';

  @override
  String get settingsScreenShareDegradationResolution => 'Maintain resolution';

  @override
  String get settingsScreenShareDegradationFramerate => 'Maintain frame rate';

  @override
  String get clientTypeBot => 'Bot';

  @override
  String get clientTypeAiAssistant => 'AI assistant';

  @override
  String get clientTypeFlSpeak => 'FlSpeak client';

  @override
  String get clientTypeServerQuery => 'ServerQuery client';

  @override
  String get memberClientSoftware => 'Client';

  @override
  String get settingsLiquidGlass => 'Liquid Glass';

  @override
  String get settingsLiquidGlassNone => 'None';

  @override
  String get settingsLiquidGlassStandard => 'Standard';

  @override
  String get settingsLiquidGlassUltra => 'Ultra';

  @override
  String get settingsThemeMode => 'Theme mode';

  @override
  String get settingsPureBlackMode => 'Pure black mode';

  @override
  String get settingsPureBlackStandard => 'Standard';

  @override
  String get settingsPureBlackOn => 'Pure black';

  @override
  String get settingsThemeColor => 'Theme color';

  @override
  String get settingsColorStyle => 'Color style';

  @override
  String get settingsColorStyleVivid => 'Vivid';

  @override
  String get settingsColorStyleTinted => 'Tinted';

  @override
  String get settingsColorStyleSoft => 'Soft';

  @override
  String get settingsColorStyleMonochrome => 'Monochrome';

  @override
  String get settingsAddColor => 'Add color';

  @override
  String get settingsCustomColor => 'Custom color';

  @override
  String get settingsColorEdit => 'Edit';

  @override
  String get settingsColorDelete => 'Delete';

  @override
  String get settingsColorGrid => 'Grid';

  @override
  String get settingsColorSpectrum => 'Spectrum';

  @override
  String get settingsColorSliders => 'Sliders';

  @override
  String get settingsColorHue => 'Hue';

  @override
  String get settingsColorSaturation => 'Saturation';

  @override
  String get settingsColorBrightness => 'Brightness';

  @override
  String get settingsColorHex => 'Hex';

  @override
  String get settingsReset => 'Reset';

  @override
  String get settingsResetThemeColorsTip => 'Reset theme colors to defaults?';

  @override
  String settingsDeleteColorTip(String color) {
    return 'Delete color $color?';
  }

  @override
  String get settingsBottomBar => 'Bottom bar';

  @override
  String get settingsBottomBarFloating => 'Floating';

  @override
  String get settingsBottomBarDocked => 'Docked';

  @override
  String get settingsFontFamily => 'Font family';

  @override
  String get settingsFontDefault => 'Default';

  @override
  String get settingsInstalledFonts => 'Installed fonts';

  @override
  String get settingsFontSearch => 'Search fonts';

  @override
  String get settingsFontNoResults => 'No matching fonts';

  @override
  String get settingsTextScale => 'Text scaling';

  @override
  String get settingsTextScaleSystem => 'Follow system';

  @override
  String get settingsTextScaleCustom => 'Custom';

  @override
  String get settingsTextScalePreview => 'Preview text at this size';

  @override
  String get navWorkspace => 'Workspace';

  @override
  String get pressBackAgainToExit => 'Press back again to exit';

  @override
  String get voiceHoldToTalk => 'Hold to talk';

  @override
  String get voiceTalking => 'Talking…';

  @override
  String get chatSwitchToText => 'Switch to text input';

  @override
  String get chatSwitchToVoice => 'Switch to voice controls';

  @override
  String get sessionNotificationChannelName => 'Voice session';

  @override
  String sessionNotificationTitle(String server, String channel) {
    return '$server · $channel';
  }

  @override
  String get sessionNotificationStatusInVoice => 'In voice';

  @override
  String get sessionNotificationStatusMuted => 'Muted';

  @override
  String get sessionNotificationStatusDeafened => 'Deafened';

  @override
  String get sessionNotificationStatusSharingScreen => 'Sharing screen';

  @override
  String get sessionNotificationStatusReconnecting => 'Reconnecting…';

  @override
  String sessionNotificationStatusCombined(String primary, String secondary) {
    return '$primary · $secondary';
  }

  @override
  String get sessionNotificationDisconnect => 'Disconnect';

  @override
  String get settingsCloseToTray => 'Close to tray';

  @override
  String get settingsShowServerQueryClients => 'Show ServerQuery clients';

  @override
  String get trayShowWindow => 'Show FlSpeak';

  @override
  String get trayMuteMic => 'Mute Mic';

  @override
  String get trayUnmuteMic => 'Unmute Mic';

  @override
  String get trayMuteSpeaker => 'Mute Speaker';

  @override
  String get trayUnmuteSpeaker => 'Unmute Speaker';

  @override
  String get traySetAway => 'Set Away';

  @override
  String get trayUnsetAway => 'Unset Away';

  @override
  String get trayQuit => 'Quit';

  @override
  String get serverConnectionOptions => 'Connection options';

  @override
  String get serverPasswordLabel => 'Server password';

  @override
  String get serverPasswordHint => 'Optional';

  @override
  String get serverDefaultChannelLabel => 'Default channel';

  @override
  String get serverDefaultChannelHint => 'Channel name or path';

  @override
  String get serverUseCurrentChannel => 'Use current channel';

  @override
  String get serverDefaultChannelPasswordLabel => 'Default channel password';

  @override
  String get serverSecretSavedPlaceholder => 'Saved';

  @override
  String get serverSecretClear => 'Clear';

  @override
  String get serverPasswordTitle => 'Server password';

  @override
  String get serverPasswordWrong => 'Server password is required or incorrect';

  @override
  String get serverDefaultChannelPasswordTitle => 'Default channel password';

  @override
  String get serverPasswordSaveOption => 'Save password for this server';

  @override
  String get serverDefaultChannelPasswordSaveOption =>
      'Save default channel password';

  @override
  String get serverSkipDefaultChannel => 'Skip default channel';

  @override
  String get serverConnectAction => 'Connect';

  @override
  String get privilegeKeyMenu => 'Use privilege key';

  @override
  String get privilegeKeyTitle => 'Use privilege key';

  @override
  String get privilegeKeyLabel => 'Privilege key';

  @override
  String get privilegeKeyRequired => 'Enter a privilege key.';

  @override
  String get privilegeKeyRedeem => 'Redeem';

  @override
  String get privilegeKeyInvalid => 'Invalid or already used privilege key';

  @override
  String get privilegeKeyPermissionDenied =>
      'You do not have permission to use a privilege key';

  @override
  String get privilegeKeySuccess => 'Privilege key redeemed';

  @override
  String get secretsLockedNotice =>
      'Saved server credentials could not be unlocked';

  @override
  String get secretsLockedHint =>
      'Reset local credentials to save new passwords';

  @override
  String get secretsResetAction => 'Reset credentials';

  @override
  String get secretsResetTitle => 'Reset local credentials';

  @override
  String get secretsResetWarning =>
      'Saved server passwords and keys will be cleared.';

  @override
  String get secretsResetConfirm => 'Reset';

  @override
  String get secretsResetSuccess => 'Local credentials reset';

  @override
  String get memberStatusPrioritySpeaker => 'Priority speaker';

  @override
  String chatTyping(String name) {
    return '$name is typing…';
  }

  @override
  String get fileAlreadyExists =>
      'A file or folder with this name already exists';

  @override
  String get fileNotFound => 'The file or folder no longer exists';

  @override
  String get filePermissionDenied =>
      'You do not have permission for this file action';

  @override
  String get fileQuotaExceeded => 'File transfer limit exceeded';

  @override
  String get fileInvalidPath => 'Invalid file or folder name';

  @override
  String get fileOperationUnsupported =>
      'This server does not support this operation';

  @override
  String get fileTransferCancelled => 'Transfer cancelled';

  @override
  String get fileUpload => 'Upload files';

  @override
  String get fileUploadSuccess => 'File uploaded';

  @override
  String get fileUploadFailed => 'Could not upload the file; try again';

  @override
  String get fileDropHint => 'Drop files to upload';

  @override
  String fileDropDirectoriesUnsupported(int count) {
    return 'Folders cannot be uploaded; skipped $count';
  }

  @override
  String fileDropInvalidSkipped(int count) {
    return 'Skipped $count unreadable items';
  }

  @override
  String get fileOverwriteTitle => 'Replace existing file?';

  @override
  String fileOverwriteBody(String name) {
    return '“$name” already exists in this folder.';
  }

  @override
  String get fileOverwriteConfirm => 'Replace';

  @override
  String get fileTransferCancel => 'Cancel transfer';

  @override
  String get fileNewFolder => 'New folder';

  @override
  String get fileNewFolderTitle => 'New folder';

  @override
  String get fileNewFolderHint => 'Folder name';

  @override
  String get fileNewFolderConfirm => 'Create';

  @override
  String get fileNewFolderUnsupported =>
      'This server does not support creating folders';

  @override
  String get fileRename => 'Rename';

  @override
  String get fileRenameTitle => 'Rename';

  @override
  String get fileRenameHint => 'New name';

  @override
  String get fileRenameConfirm => 'Rename';

  @override
  String get fileDelete => 'Delete';

  @override
  String fileDeleteTitle(String name) {
    return 'Delete “$name”?';
  }

  @override
  String get fileDeleteBody => 'This cannot be undone.';

  @override
  String fileDeleteDirBody(int count, String size) {
    return 'Contains $count files ($size). This cannot be undone.';
  }

  @override
  String get fileDeleteConfirm => 'Delete';

  @override
  String fileBatchPartialFailure(int succeeded, int failed) {
    return 'Completed $succeeded, failed $failed';
  }

  @override
  String fileBatchCancelled(int succeeded) {
    return 'Cancelled after $succeeded items';
  }

  @override
  String get fileMoreActions => 'More actions';

  @override
  String get imageUploadModeTsServer => 'Server files';

  @override
  String get imageUploadModeHttpPut => 'Custom image host';

  @override
  String get chatImageTsChannelOnly =>
      'Only the current channel supports server file images; switch to a custom image host';

  @override
  String get chatImageChannelLocked =>
      'Unlock this channel in Files to view images';

  @override
  String get chatImageChannelUnavailable =>
      'Image is only available in its original channel';

  @override
  String get chatExternalImageTapToLoad => 'Tap to load external image';

  @override
  String get chatExternalImageConfirmTitle => 'Load external image';

  @override
  String get chatExternalImageConfirmLoad => 'Load image';

  @override
  String get chatExternalImageCopyLink => 'Copy link';

  @override
  String get streamViewersTitle => 'Viewers';

  @override
  String get streamViewersEmpty => 'No viewers';

  @override
  String get streamViewerKick => 'Remove viewer';

  @override
  String get streamQualityStats => 'Stream stats';

  @override
  String get streamQualityStatsShow => 'Show stream stats';

  @override
  String get streamQualityStatsHide => 'Hide stream stats';

  @override
  String get streamQualityResolution => 'Resolution';

  @override
  String get streamQualityFps => 'FPS';

  @override
  String get streamQualityBitrate => 'Bitrate';

  @override
  String get streamQualityPacketLoss => 'Packet loss';

  @override
  String get streamQualityCodec => 'Codec';

  @override
  String get mediaSaveImage => 'Save image';

  @override
  String get mediaSaveSuccess => 'Image saved';

  @override
  String get mediaSaveFailed => 'Could not save the image; try again';

  @override
  String get mediaZoomIn => 'Zoom in';

  @override
  String get mediaZoomOut => 'Zoom out';

  @override
  String chatImageStackExpand(int count) {
    return 'Expand $count';
  }

  @override
  String get chatImageStackCollapse => 'Collapse';

  @override
  String get memberLocalVolume => 'Local volume';

  @override
  String get memberLocalAudio => 'Local audio';

  @override
  String get memberLocalVolumeReset => 'Reset local volume';

  @override
  String get memberLocalMute => 'Local mute';

  @override
  String get memberLocallyMuted => 'Locally muted';

  @override
  String get settingsSoundCues => 'Sound cues';

  @override
  String get settingsSoundCuesEnabled => 'Enable sound cues';

  @override
  String get settingsSoundCuesVolume => 'Cue volume';

  @override
  String get settingsSoundCuesEvents => 'Events';

  @override
  String get settingsSoundCueGroupConnection => 'Connection';

  @override
  String get settingsSoundCueGroupChannel => 'Channel';

  @override
  String get settingsSoundCueGroupPoke => 'Poke';

  @override
  String get settingsSoundCueGroupDirectMessage => 'Direct message';

  @override
  String get settingsSoundCueGroupMicrophone => 'Microphone';

  @override
  String get settingsSoundCueGroupSpeaker => 'Speaker';

  @override
  String get settingsSoundCueGroupScreenShare => 'Screen share';

  @override
  String get settingsSoundCueConnect => 'Connected';

  @override
  String get settingsSoundCueDisconnect => 'Disconnected';

  @override
  String get settingsSoundCueChannelJoin => 'Member joined channel';

  @override
  String get settingsSoundCueChannelLeave => 'Member left channel';

  @override
  String get settingsSoundCuePoke => 'Poked';

  @override
  String get settingsSoundCueDmReceive => 'Direct message received';

  @override
  String get settingsSoundCueMicUnmute => 'Microphone on';

  @override
  String get settingsSoundCueMicMute => 'Microphone off';

  @override
  String get settingsSoundCueSpeakerUnmute => 'Speaker on';

  @override
  String get settingsSoundCueSpeakerMute => 'Speaker off';

  @override
  String get settingsSoundCueStreamStart => 'Screen share started';

  @override
  String get settingsSoundCueStreamJoin => 'Joined screen share';

  @override
  String get settingsSoundCueStreamStop => 'Screen share ended';

  @override
  String get settingsSoundCuePreview => 'Preview';

  @override
  String get settingsSoundCueReplace => 'Replace';

  @override
  String get settingsSoundCueReset => 'Reset';

  @override
  String get settingsSoundCueDefault => 'Built-in';

  @override
  String get settingsSoundCueCustom => 'Custom';

  @override
  String soundCueTooLarge(String maxSize) {
    return 'Audio file exceeds the $maxSize limit';
  }

  @override
  String soundCueTooLong(int maxSecs) {
    return 'Audio clip must be $maxSecs seconds or shorter';
  }

  @override
  String get soundCueUnsupportedFormat =>
      'Unsupported or unreadable audio file';

  @override
  String get imageUploadModeCloud => 'Cloud host';

  @override
  String get cloudImageCdkLabel => 'Redemption code';

  @override
  String get cloudImageCdkHint => 'FLS-XXXX-XXXX-XXXX-XXXX';

  @override
  String get cloudImageCdkRequired =>
      'Cloud host needs a redemption code; open settings to add one';

  @override
  String get cloudImageCdkMissingGuide =>
      'Enter a redemption code to start using Cloud host';

  @override
  String get cloudImageGetCode => 'Get redemption code';

  @override
  String get cloudImageErrorInvalid => 'Invalid redemption code';

  @override
  String get cloudImageErrorExpired => 'This redemption code has expired';

  @override
  String get cloudImageErrorBlocked => 'This redemption code has been disabled';

  @override
  String get cloudImageErrorQuotaExceeded =>
      'Cloud image monthly quota reached; tap to view';

  @override
  String cloudImageErrorQuotaExceededWithReset(String date) {
    return 'Cloud image monthly quota reached (resets $date); tap to view';
  }

  @override
  String get cloudImageErrorDailyIpLimit =>
      'Daily device limit reached for this code, resets tomorrow; tap to view';

  @override
  String get cloudImageErrorContentBlocked =>
      'This image was blocked by safety policy';

  @override
  String cloudImageQuotaLowWarning(String remaining) {
    return 'Cloud image quota below 15% ($remaining left); tap to view';
  }

  @override
  String get cloudImageStatusActive => 'Active';

  @override
  String get cloudImageStatusExpired => 'Expired';

  @override
  String get cloudImageStatusBlocked => 'Disabled';

  @override
  String get cloudImageStatusQuotaExceeded => 'Quota reached';

  @override
  String get cloudImageStatusDailyIpLimit => 'Device limit reached';

  @override
  String cloudImageDailyDevices(int used, int limit) {
    return 'Devices today $used / $limit';
  }

  @override
  String get cloudImageSharedCodeHint =>
      'If this is a shared code, switch to your own code for dedicated quota.';

  @override
  String cloudImageExpiresAt(String date) {
    return 'Expires $date';
  }

  @override
  String cloudImageQuotaUsage(String used, String total) {
    return '$used / $total';
  }

  @override
  String cloudImageQuotaRemaining(String remaining) {
    return 'Remaining $remaining';
  }

  @override
  String cloudImageQuotaResetsAt(String date) {
    return 'Resets $date';
  }

  @override
  String get cloudImageQuotaRefresh => 'Refresh quota';

  @override
  String get cloudImageQuotaUnavailable => 'Could not load quota';

  @override
  String get imageUploadService => 'Service';

  @override
  String get imageUploadModeLabel => 'Upload mode';

  @override
  String get imageHostSaved => 'Image upload settings saved';

  @override
  String get cloudImageShowCode => 'Show redemption code';

  @override
  String get cloudImageHideCode => 'Hide redemption code';

  @override
  String get cloudImageClearCode => 'Clear redemption code';

  @override
  String get channelCollapse => 'Collapse channel';

  @override
  String get channelExpand => 'Expand channel';

  @override
  String channelUnreadCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count unread messages',
      one: '1 unread message',
    );
    return '$_temp0';
  }

  @override
  String get chatBackToBottom => 'Back to bottom';

  @override
  String chatUnreadBelow(String count) {
    return '$count new';
  }

  @override
  String get chatSearchMessages => 'Search messages';

  @override
  String get chatSearchHint => 'Search this conversation';

  @override
  String get chatSearchPrevious => 'Previous match';

  @override
  String get chatSearchNext => 'Next match';

  @override
  String chatSearchMatchCount(int current, int total) {
    return '$current / $total';
  }

  @override
  String get chatLoadOlder => 'Load older messages';

  @override
  String get settingsClearChatHistory => 'Clear chat history';

  @override
  String get settingsClearChatHistoryTitle => 'Clear local chat history?';

  @override
  String get settingsClearChatHistoryBody => 'This cannot be undone.';

  @override
  String get settingsClearChatHistoryConfirm => 'Clear';

  @override
  String get settingsChatHistoryCleared => 'Local chat history cleared';

  @override
  String get settingsHotkeyDisconnect => 'Disconnect';

  @override
  String get settingsHotkeyToggleScreenShare => 'Toggle screen share';

  @override
  String get settingsStorage => 'Storage';

  @override
  String get settingsStorageDirectories => 'Directories';

  @override
  String get settingsStorageDataDir => 'Data directory';

  @override
  String get settingsStorageCacheDir => 'Cache directory';

  @override
  String get settingsStorageLogDir => 'Log directory';

  @override
  String get settingsStorageCopyPath => 'Copy path';

  @override
  String get settingsStorageLogs => 'Logs';

  @override
  String get settingsExportLogs => 'Export logs';

  @override
  String get settingsLogsExported => 'Logs exported';

  @override
  String get settingsExportLogsEmpty => 'No logs to export';

  @override
  String get settingsExportLogsFailed => 'Failed to export logs';

  @override
  String get settingsStorageCleanup => 'Cleanup';

  @override
  String get settingsClearCache => 'Clear cache';

  @override
  String get settingsCacheCleared => 'Cache cleared';

  @override
  String get errorIdentityStoreLocked =>
      'Could not read identity data; restore it before editing';

  @override
  String get errorIdentityNotFound => 'Identity not found';

  @override
  String get errorIdentityCorrupted => 'This identity is corrupted';

  @override
  String get errorIdentityAlreadyExists =>
      'This identity already exists locally';

  @override
  String get errorIdentityInUse =>
      'Cannot delete an identity while it is connected or reconnecting';

  @override
  String get errorIdentityIsLast => 'At least one identity must be kept';

  @override
  String get errorIdentityUpgrading =>
      'Cannot delete an identity while its security level is upgrading';

  @override
  String errorIdentityImportTooLarge(String limit) {
    return 'The identity file exceeds the $limit limit';
  }

  @override
  String get errorIdentityImportInvalid =>
      'Invalid or corrupted TeamSpeak 3 identity file';

  @override
  String get errorIdentityImportReadFailed =>
      'Could not read the selected identity file';

  @override
  String get noticeIdentityStoreLocked =>
      'Could not read identity data; editing is locked';

  @override
  String get identityStoreLockedBanner => 'Could not read identity data';

  @override
  String get identityStoreLockedHint =>
      'Editing is paused until identity data is restored';

  @override
  String identityActions(String nickname) {
    return 'Actions for $nickname';
  }

  @override
  String get identityCreate => 'New identity';

  @override
  String get identityCreateButton => 'New';

  @override
  String get identityCreateAction => 'Create';

  @override
  String get identitySetAsActive => 'Set as active identity';

  @override
  String get identityImportTitle => 'Import identity';

  @override
  String get identityImportAction => 'Import';

  @override
  String identityImportDuplicate(String nickname) {
    return 'Already exists as “$nickname”';
  }

  @override
  String get identityImportSwitchExisting => 'Switch to existing';

  @override
  String get identityImportPickFailed => 'Could not select the identity file';

  @override
  String get identityDetailsShow => 'Show details';

  @override
  String get identityDetailsHide => 'Hide details';

  @override
  String get identitySecurityLevel => 'Security level';

  @override
  String get identityTs3Uid => 'TS3 UID';

  @override
  String get identityTs6Uid => 'TS6 UID';

  @override
  String get identityDelete => 'Delete identity';

  @override
  String identityDeleteTitle(String nickname) {
    return 'Delete “$nickname”?';
  }

  @override
  String get identityDeleteBody => 'This cannot be undone.';

  @override
  String identityDeleteBodyWithServers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'This cannot be undone, and $count bound servers will switch to the active identity.',
      one: 'This cannot be undone, and 1 bound server will switch to the active identity.',
    );
    return '$_temp0';
  }

  @override
  String get identityDeleteConfirm => 'Delete';

  @override
  String get identityDeleted => 'Identity deleted';

  @override
  String get identityCreated => 'Identity created';

  @override
  String get identityImported => 'Identity imported';

  @override
  String get serverIdentityLabel => 'Identity';

  @override
  String get serverIdentityFollowActive => 'Follow active identity';

  @override
  String get serverIdentityUnavailable => 'Bound identity unavailable';

  @override
  String get memberWebPanel => 'Web panel';

  @override
  String get webPanelOpenAction => 'Open panel';

  @override
  String get webPanelConfirmTitle => 'Open external panel';

  @override
  String get webPanelConfirmOpen => 'Open';

  @override
  String get webPanelUnavailable => 'Panel link is unavailable';

  @override
  String get webPanelOpenFailed => 'Could not open the external panel';
}
