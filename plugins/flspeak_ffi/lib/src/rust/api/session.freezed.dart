// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'session.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$CoreError {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError()';
}


}

/// @nodoc
class $CoreErrorCopyWith<$Res>  {
$CoreErrorCopyWith(CoreError _, $Res Function(CoreError) __);
}


/// Adds pattern-matching-related methods to [CoreError].
extension CoreErrorPatterns on CoreError {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( CoreError_InvalidAddress value)?  invalidAddress,TResult Function( CoreError_BlockedAddress value)?  blockedAddress,TResult Function( CoreError_Connection value)?  connection,TResult Function( CoreError_Timeout value)?  timeout,TResult Function( CoreError_ConnectCancelled value)?  connectCancelled,TResult Function( CoreError_ConnectRejected value)?  connectRejected,TResult Function( CoreError_IdentityUpgradeStarted value)?  identityUpgradeStarted,TResult Function( CoreError_InvalidParameterSize value)?  invalidParameterSize,TResult Function( CoreError_ServerPasswordRequired value)?  serverPasswordRequired,TResult Function( CoreError_ChannelPasswordRequired value)?  channelPasswordRequired,TResult Function( CoreError_PrivilegeKeyInvalid value)?  privilegeKeyInvalid,TResult Function( CoreError_PrivilegeKeyPermissionDenied value)?  privilegeKeyPermissionDenied,TResult Function( CoreError_SecretsLocked value)?  secretsLocked,TResult Function( CoreError_IdentityStoreLocked value)?  identityStoreLocked,TResult Function( CoreError_IdentityNotFound value)?  identityNotFound,TResult Function( CoreError_IdentityCorrupted value)?  identityCorrupted,TResult Function( CoreError_IdentityAlreadyExists value)?  identityAlreadyExists,TResult Function( CoreError_IdentityInUse value)?  identityInUse,TResult Function( CoreError_IdentityIsLast value)?  identityIsLast,TResult Function( CoreError_IdentityUpgrading value)?  identityUpgrading,TResult Function( CoreError_IdentityImportTooLarge value)?  identityImportTooLarge,TResult Function( CoreError_IdentityImportInvalid value)?  identityImportInvalid,TResult Function( CoreError_IdentityImportReadFailed value)?  identityImportReadFailed,TResult Function( CoreError_AvatarTooLarge value)?  avatarTooLarge,TResult Function( CoreError_AvatarPermissionDenied value)?  avatarPermissionDenied,TResult Function( CoreError_AvatarUnsupportedFormat value)?  avatarUnsupportedFormat,TResult Function( CoreError_AvatarUnavailable value)?  avatarUnavailable,TResult Function( CoreError_ImageTooLarge value)?  imageTooLarge,TResult Function( CoreError_ImageUnsupportedFormat value)?  imageUnsupportedFormat,TResult Function( CoreError_ExternalImageConfirmationRequired value)?  externalImageConfirmationRequired,TResult Function( CoreError_CloudCdkInvalid value)?  cloudCdkInvalid,TResult Function( CoreError_CloudCdkExpired value)?  cloudCdkExpired,TResult Function( CoreError_CloudCdkBlocked value)?  cloudCdkBlocked,TResult Function( CoreError_CloudQuotaExceeded value)?  cloudQuotaExceeded,TResult Function( CoreError_CloudDailyIpLimit value)?  cloudDailyIpLimit,TResult Function( CoreError_CloudContentBlocked value)?  cloudContentBlocked,TResult Function( CoreError_FileAlreadyExists value)?  fileAlreadyExists,TResult Function( CoreError_FileNotFound value)?  fileNotFound,TResult Function( CoreError_FilePermissionDenied value)?  filePermissionDenied,TResult Function( CoreError_FileQuotaExceeded value)?  fileQuotaExceeded,TResult Function( CoreError_FileInvalidPath value)?  fileInvalidPath,TResult Function( CoreError_ScreenShareUnsupported value)?  screenShareUnsupported,TResult Function( CoreError_OperationUnsupported value)?  operationUnsupported,TResult Function( CoreError_PermissionDenied value)?  permissionDenied,TResult Function( CoreError_MemberUnavailable value)?  memberUnavailable,TResult Function( CoreError_GroupUnavailable value)?  groupUnavailable,TResult Function( CoreError_OperationFailed value)?  operationFailed,TResult Function( CoreError_TransferCancelled value)?  transferCancelled,TResult Function( CoreError_SoundCueTooLarge value)?  soundCueTooLarge,TResult Function( CoreError_SoundCueTooLong value)?  soundCueTooLong,TResult Function( CoreError_SoundCueUnsupportedFormat value)?  soundCueUnsupportedFormat,TResult Function( CoreError_Internal value)?  internal,required TResult orElse(),}){
final _that = this;
switch (_that) {
case CoreError_InvalidAddress() when invalidAddress != null:
return invalidAddress(_that);case CoreError_BlockedAddress() when blockedAddress != null:
return blockedAddress(_that);case CoreError_Connection() when connection != null:
return connection(_that);case CoreError_Timeout() when timeout != null:
return timeout(_that);case CoreError_ConnectCancelled() when connectCancelled != null:
return connectCancelled(_that);case CoreError_ConnectRejected() when connectRejected != null:
return connectRejected(_that);case CoreError_IdentityUpgradeStarted() when identityUpgradeStarted != null:
return identityUpgradeStarted(_that);case CoreError_InvalidParameterSize() when invalidParameterSize != null:
return invalidParameterSize(_that);case CoreError_ServerPasswordRequired() when serverPasswordRequired != null:
return serverPasswordRequired(_that);case CoreError_ChannelPasswordRequired() when channelPasswordRequired != null:
return channelPasswordRequired(_that);case CoreError_PrivilegeKeyInvalid() when privilegeKeyInvalid != null:
return privilegeKeyInvalid(_that);case CoreError_PrivilegeKeyPermissionDenied() when privilegeKeyPermissionDenied != null:
return privilegeKeyPermissionDenied(_that);case CoreError_SecretsLocked() when secretsLocked != null:
return secretsLocked(_that);case CoreError_IdentityStoreLocked() when identityStoreLocked != null:
return identityStoreLocked(_that);case CoreError_IdentityNotFound() when identityNotFound != null:
return identityNotFound(_that);case CoreError_IdentityCorrupted() when identityCorrupted != null:
return identityCorrupted(_that);case CoreError_IdentityAlreadyExists() when identityAlreadyExists != null:
return identityAlreadyExists(_that);case CoreError_IdentityInUse() when identityInUse != null:
return identityInUse(_that);case CoreError_IdentityIsLast() when identityIsLast != null:
return identityIsLast(_that);case CoreError_IdentityUpgrading() when identityUpgrading != null:
return identityUpgrading(_that);case CoreError_IdentityImportTooLarge() when identityImportTooLarge != null:
return identityImportTooLarge(_that);case CoreError_IdentityImportInvalid() when identityImportInvalid != null:
return identityImportInvalid(_that);case CoreError_IdentityImportReadFailed() when identityImportReadFailed != null:
return identityImportReadFailed(_that);case CoreError_AvatarTooLarge() when avatarTooLarge != null:
return avatarTooLarge(_that);case CoreError_AvatarPermissionDenied() when avatarPermissionDenied != null:
return avatarPermissionDenied(_that);case CoreError_AvatarUnsupportedFormat() when avatarUnsupportedFormat != null:
return avatarUnsupportedFormat(_that);case CoreError_AvatarUnavailable() when avatarUnavailable != null:
return avatarUnavailable(_that);case CoreError_ImageTooLarge() when imageTooLarge != null:
return imageTooLarge(_that);case CoreError_ImageUnsupportedFormat() when imageUnsupportedFormat != null:
return imageUnsupportedFormat(_that);case CoreError_ExternalImageConfirmationRequired() when externalImageConfirmationRequired != null:
return externalImageConfirmationRequired(_that);case CoreError_CloudCdkInvalid() when cloudCdkInvalid != null:
return cloudCdkInvalid(_that);case CoreError_CloudCdkExpired() when cloudCdkExpired != null:
return cloudCdkExpired(_that);case CoreError_CloudCdkBlocked() when cloudCdkBlocked != null:
return cloudCdkBlocked(_that);case CoreError_CloudQuotaExceeded() when cloudQuotaExceeded != null:
return cloudQuotaExceeded(_that);case CoreError_CloudDailyIpLimit() when cloudDailyIpLimit != null:
return cloudDailyIpLimit(_that);case CoreError_CloudContentBlocked() when cloudContentBlocked != null:
return cloudContentBlocked(_that);case CoreError_FileAlreadyExists() when fileAlreadyExists != null:
return fileAlreadyExists(_that);case CoreError_FileNotFound() when fileNotFound != null:
return fileNotFound(_that);case CoreError_FilePermissionDenied() when filePermissionDenied != null:
return filePermissionDenied(_that);case CoreError_FileQuotaExceeded() when fileQuotaExceeded != null:
return fileQuotaExceeded(_that);case CoreError_FileInvalidPath() when fileInvalidPath != null:
return fileInvalidPath(_that);case CoreError_ScreenShareUnsupported() when screenShareUnsupported != null:
return screenShareUnsupported(_that);case CoreError_OperationUnsupported() when operationUnsupported != null:
return operationUnsupported(_that);case CoreError_PermissionDenied() when permissionDenied != null:
return permissionDenied(_that);case CoreError_MemberUnavailable() when memberUnavailable != null:
return memberUnavailable(_that);case CoreError_GroupUnavailable() when groupUnavailable != null:
return groupUnavailable(_that);case CoreError_OperationFailed() when operationFailed != null:
return operationFailed(_that);case CoreError_TransferCancelled() when transferCancelled != null:
return transferCancelled(_that);case CoreError_SoundCueTooLarge() when soundCueTooLarge != null:
return soundCueTooLarge(_that);case CoreError_SoundCueTooLong() when soundCueTooLong != null:
return soundCueTooLong(_that);case CoreError_SoundCueUnsupportedFormat() when soundCueUnsupportedFormat != null:
return soundCueUnsupportedFormat(_that);case CoreError_Internal() when internal != null:
return internal(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( CoreError_InvalidAddress value)  invalidAddress,required TResult Function( CoreError_BlockedAddress value)  blockedAddress,required TResult Function( CoreError_Connection value)  connection,required TResult Function( CoreError_Timeout value)  timeout,required TResult Function( CoreError_ConnectCancelled value)  connectCancelled,required TResult Function( CoreError_ConnectRejected value)  connectRejected,required TResult Function( CoreError_IdentityUpgradeStarted value)  identityUpgradeStarted,required TResult Function( CoreError_InvalidParameterSize value)  invalidParameterSize,required TResult Function( CoreError_ServerPasswordRequired value)  serverPasswordRequired,required TResult Function( CoreError_ChannelPasswordRequired value)  channelPasswordRequired,required TResult Function( CoreError_PrivilegeKeyInvalid value)  privilegeKeyInvalid,required TResult Function( CoreError_PrivilegeKeyPermissionDenied value)  privilegeKeyPermissionDenied,required TResult Function( CoreError_SecretsLocked value)  secretsLocked,required TResult Function( CoreError_IdentityStoreLocked value)  identityStoreLocked,required TResult Function( CoreError_IdentityNotFound value)  identityNotFound,required TResult Function( CoreError_IdentityCorrupted value)  identityCorrupted,required TResult Function( CoreError_IdentityAlreadyExists value)  identityAlreadyExists,required TResult Function( CoreError_IdentityInUse value)  identityInUse,required TResult Function( CoreError_IdentityIsLast value)  identityIsLast,required TResult Function( CoreError_IdentityUpgrading value)  identityUpgrading,required TResult Function( CoreError_IdentityImportTooLarge value)  identityImportTooLarge,required TResult Function( CoreError_IdentityImportInvalid value)  identityImportInvalid,required TResult Function( CoreError_IdentityImportReadFailed value)  identityImportReadFailed,required TResult Function( CoreError_AvatarTooLarge value)  avatarTooLarge,required TResult Function( CoreError_AvatarPermissionDenied value)  avatarPermissionDenied,required TResult Function( CoreError_AvatarUnsupportedFormat value)  avatarUnsupportedFormat,required TResult Function( CoreError_AvatarUnavailable value)  avatarUnavailable,required TResult Function( CoreError_ImageTooLarge value)  imageTooLarge,required TResult Function( CoreError_ImageUnsupportedFormat value)  imageUnsupportedFormat,required TResult Function( CoreError_ExternalImageConfirmationRequired value)  externalImageConfirmationRequired,required TResult Function( CoreError_CloudCdkInvalid value)  cloudCdkInvalid,required TResult Function( CoreError_CloudCdkExpired value)  cloudCdkExpired,required TResult Function( CoreError_CloudCdkBlocked value)  cloudCdkBlocked,required TResult Function( CoreError_CloudQuotaExceeded value)  cloudQuotaExceeded,required TResult Function( CoreError_CloudDailyIpLimit value)  cloudDailyIpLimit,required TResult Function( CoreError_CloudContentBlocked value)  cloudContentBlocked,required TResult Function( CoreError_FileAlreadyExists value)  fileAlreadyExists,required TResult Function( CoreError_FileNotFound value)  fileNotFound,required TResult Function( CoreError_FilePermissionDenied value)  filePermissionDenied,required TResult Function( CoreError_FileQuotaExceeded value)  fileQuotaExceeded,required TResult Function( CoreError_FileInvalidPath value)  fileInvalidPath,required TResult Function( CoreError_ScreenShareUnsupported value)  screenShareUnsupported,required TResult Function( CoreError_OperationUnsupported value)  operationUnsupported,required TResult Function( CoreError_PermissionDenied value)  permissionDenied,required TResult Function( CoreError_MemberUnavailable value)  memberUnavailable,required TResult Function( CoreError_GroupUnavailable value)  groupUnavailable,required TResult Function( CoreError_OperationFailed value)  operationFailed,required TResult Function( CoreError_TransferCancelled value)  transferCancelled,required TResult Function( CoreError_SoundCueTooLarge value)  soundCueTooLarge,required TResult Function( CoreError_SoundCueTooLong value)  soundCueTooLong,required TResult Function( CoreError_SoundCueUnsupportedFormat value)  soundCueUnsupportedFormat,required TResult Function( CoreError_Internal value)  internal,}){
final _that = this;
switch (_that) {
case CoreError_InvalidAddress():
return invalidAddress(_that);case CoreError_BlockedAddress():
return blockedAddress(_that);case CoreError_Connection():
return connection(_that);case CoreError_Timeout():
return timeout(_that);case CoreError_ConnectCancelled():
return connectCancelled(_that);case CoreError_ConnectRejected():
return connectRejected(_that);case CoreError_IdentityUpgradeStarted():
return identityUpgradeStarted(_that);case CoreError_InvalidParameterSize():
return invalidParameterSize(_that);case CoreError_ServerPasswordRequired():
return serverPasswordRequired(_that);case CoreError_ChannelPasswordRequired():
return channelPasswordRequired(_that);case CoreError_PrivilegeKeyInvalid():
return privilegeKeyInvalid(_that);case CoreError_PrivilegeKeyPermissionDenied():
return privilegeKeyPermissionDenied(_that);case CoreError_SecretsLocked():
return secretsLocked(_that);case CoreError_IdentityStoreLocked():
return identityStoreLocked(_that);case CoreError_IdentityNotFound():
return identityNotFound(_that);case CoreError_IdentityCorrupted():
return identityCorrupted(_that);case CoreError_IdentityAlreadyExists():
return identityAlreadyExists(_that);case CoreError_IdentityInUse():
return identityInUse(_that);case CoreError_IdentityIsLast():
return identityIsLast(_that);case CoreError_IdentityUpgrading():
return identityUpgrading(_that);case CoreError_IdentityImportTooLarge():
return identityImportTooLarge(_that);case CoreError_IdentityImportInvalid():
return identityImportInvalid(_that);case CoreError_IdentityImportReadFailed():
return identityImportReadFailed(_that);case CoreError_AvatarTooLarge():
return avatarTooLarge(_that);case CoreError_AvatarPermissionDenied():
return avatarPermissionDenied(_that);case CoreError_AvatarUnsupportedFormat():
return avatarUnsupportedFormat(_that);case CoreError_AvatarUnavailable():
return avatarUnavailable(_that);case CoreError_ImageTooLarge():
return imageTooLarge(_that);case CoreError_ImageUnsupportedFormat():
return imageUnsupportedFormat(_that);case CoreError_ExternalImageConfirmationRequired():
return externalImageConfirmationRequired(_that);case CoreError_CloudCdkInvalid():
return cloudCdkInvalid(_that);case CoreError_CloudCdkExpired():
return cloudCdkExpired(_that);case CoreError_CloudCdkBlocked():
return cloudCdkBlocked(_that);case CoreError_CloudQuotaExceeded():
return cloudQuotaExceeded(_that);case CoreError_CloudDailyIpLimit():
return cloudDailyIpLimit(_that);case CoreError_CloudContentBlocked():
return cloudContentBlocked(_that);case CoreError_FileAlreadyExists():
return fileAlreadyExists(_that);case CoreError_FileNotFound():
return fileNotFound(_that);case CoreError_FilePermissionDenied():
return filePermissionDenied(_that);case CoreError_FileQuotaExceeded():
return fileQuotaExceeded(_that);case CoreError_FileInvalidPath():
return fileInvalidPath(_that);case CoreError_ScreenShareUnsupported():
return screenShareUnsupported(_that);case CoreError_OperationUnsupported():
return operationUnsupported(_that);case CoreError_PermissionDenied():
return permissionDenied(_that);case CoreError_MemberUnavailable():
return memberUnavailable(_that);case CoreError_GroupUnavailable():
return groupUnavailable(_that);case CoreError_OperationFailed():
return operationFailed(_that);case CoreError_TransferCancelled():
return transferCancelled(_that);case CoreError_SoundCueTooLarge():
return soundCueTooLarge(_that);case CoreError_SoundCueTooLong():
return soundCueTooLong(_that);case CoreError_SoundCueUnsupportedFormat():
return soundCueUnsupportedFormat(_that);case CoreError_Internal():
return internal(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( CoreError_InvalidAddress value)?  invalidAddress,TResult? Function( CoreError_BlockedAddress value)?  blockedAddress,TResult? Function( CoreError_Connection value)?  connection,TResult? Function( CoreError_Timeout value)?  timeout,TResult? Function( CoreError_ConnectCancelled value)?  connectCancelled,TResult? Function( CoreError_ConnectRejected value)?  connectRejected,TResult? Function( CoreError_IdentityUpgradeStarted value)?  identityUpgradeStarted,TResult? Function( CoreError_InvalidParameterSize value)?  invalidParameterSize,TResult? Function( CoreError_ServerPasswordRequired value)?  serverPasswordRequired,TResult? Function( CoreError_ChannelPasswordRequired value)?  channelPasswordRequired,TResult? Function( CoreError_PrivilegeKeyInvalid value)?  privilegeKeyInvalid,TResult? Function( CoreError_PrivilegeKeyPermissionDenied value)?  privilegeKeyPermissionDenied,TResult? Function( CoreError_SecretsLocked value)?  secretsLocked,TResult? Function( CoreError_IdentityStoreLocked value)?  identityStoreLocked,TResult? Function( CoreError_IdentityNotFound value)?  identityNotFound,TResult? Function( CoreError_IdentityCorrupted value)?  identityCorrupted,TResult? Function( CoreError_IdentityAlreadyExists value)?  identityAlreadyExists,TResult? Function( CoreError_IdentityInUse value)?  identityInUse,TResult? Function( CoreError_IdentityIsLast value)?  identityIsLast,TResult? Function( CoreError_IdentityUpgrading value)?  identityUpgrading,TResult? Function( CoreError_IdentityImportTooLarge value)?  identityImportTooLarge,TResult? Function( CoreError_IdentityImportInvalid value)?  identityImportInvalid,TResult? Function( CoreError_IdentityImportReadFailed value)?  identityImportReadFailed,TResult? Function( CoreError_AvatarTooLarge value)?  avatarTooLarge,TResult? Function( CoreError_AvatarPermissionDenied value)?  avatarPermissionDenied,TResult? Function( CoreError_AvatarUnsupportedFormat value)?  avatarUnsupportedFormat,TResult? Function( CoreError_AvatarUnavailable value)?  avatarUnavailable,TResult? Function( CoreError_ImageTooLarge value)?  imageTooLarge,TResult? Function( CoreError_ImageUnsupportedFormat value)?  imageUnsupportedFormat,TResult? Function( CoreError_ExternalImageConfirmationRequired value)?  externalImageConfirmationRequired,TResult? Function( CoreError_CloudCdkInvalid value)?  cloudCdkInvalid,TResult? Function( CoreError_CloudCdkExpired value)?  cloudCdkExpired,TResult? Function( CoreError_CloudCdkBlocked value)?  cloudCdkBlocked,TResult? Function( CoreError_CloudQuotaExceeded value)?  cloudQuotaExceeded,TResult? Function( CoreError_CloudDailyIpLimit value)?  cloudDailyIpLimit,TResult? Function( CoreError_CloudContentBlocked value)?  cloudContentBlocked,TResult? Function( CoreError_FileAlreadyExists value)?  fileAlreadyExists,TResult? Function( CoreError_FileNotFound value)?  fileNotFound,TResult? Function( CoreError_FilePermissionDenied value)?  filePermissionDenied,TResult? Function( CoreError_FileQuotaExceeded value)?  fileQuotaExceeded,TResult? Function( CoreError_FileInvalidPath value)?  fileInvalidPath,TResult? Function( CoreError_ScreenShareUnsupported value)?  screenShareUnsupported,TResult? Function( CoreError_OperationUnsupported value)?  operationUnsupported,TResult? Function( CoreError_PermissionDenied value)?  permissionDenied,TResult? Function( CoreError_MemberUnavailable value)?  memberUnavailable,TResult? Function( CoreError_GroupUnavailable value)?  groupUnavailable,TResult? Function( CoreError_OperationFailed value)?  operationFailed,TResult? Function( CoreError_TransferCancelled value)?  transferCancelled,TResult? Function( CoreError_SoundCueTooLarge value)?  soundCueTooLarge,TResult? Function( CoreError_SoundCueTooLong value)?  soundCueTooLong,TResult? Function( CoreError_SoundCueUnsupportedFormat value)?  soundCueUnsupportedFormat,TResult? Function( CoreError_Internal value)?  internal,}){
final _that = this;
switch (_that) {
case CoreError_InvalidAddress() when invalidAddress != null:
return invalidAddress(_that);case CoreError_BlockedAddress() when blockedAddress != null:
return blockedAddress(_that);case CoreError_Connection() when connection != null:
return connection(_that);case CoreError_Timeout() when timeout != null:
return timeout(_that);case CoreError_ConnectCancelled() when connectCancelled != null:
return connectCancelled(_that);case CoreError_ConnectRejected() when connectRejected != null:
return connectRejected(_that);case CoreError_IdentityUpgradeStarted() when identityUpgradeStarted != null:
return identityUpgradeStarted(_that);case CoreError_InvalidParameterSize() when invalidParameterSize != null:
return invalidParameterSize(_that);case CoreError_ServerPasswordRequired() when serverPasswordRequired != null:
return serverPasswordRequired(_that);case CoreError_ChannelPasswordRequired() when channelPasswordRequired != null:
return channelPasswordRequired(_that);case CoreError_PrivilegeKeyInvalid() when privilegeKeyInvalid != null:
return privilegeKeyInvalid(_that);case CoreError_PrivilegeKeyPermissionDenied() when privilegeKeyPermissionDenied != null:
return privilegeKeyPermissionDenied(_that);case CoreError_SecretsLocked() when secretsLocked != null:
return secretsLocked(_that);case CoreError_IdentityStoreLocked() when identityStoreLocked != null:
return identityStoreLocked(_that);case CoreError_IdentityNotFound() when identityNotFound != null:
return identityNotFound(_that);case CoreError_IdentityCorrupted() when identityCorrupted != null:
return identityCorrupted(_that);case CoreError_IdentityAlreadyExists() when identityAlreadyExists != null:
return identityAlreadyExists(_that);case CoreError_IdentityInUse() when identityInUse != null:
return identityInUse(_that);case CoreError_IdentityIsLast() when identityIsLast != null:
return identityIsLast(_that);case CoreError_IdentityUpgrading() when identityUpgrading != null:
return identityUpgrading(_that);case CoreError_IdentityImportTooLarge() when identityImportTooLarge != null:
return identityImportTooLarge(_that);case CoreError_IdentityImportInvalid() when identityImportInvalid != null:
return identityImportInvalid(_that);case CoreError_IdentityImportReadFailed() when identityImportReadFailed != null:
return identityImportReadFailed(_that);case CoreError_AvatarTooLarge() when avatarTooLarge != null:
return avatarTooLarge(_that);case CoreError_AvatarPermissionDenied() when avatarPermissionDenied != null:
return avatarPermissionDenied(_that);case CoreError_AvatarUnsupportedFormat() when avatarUnsupportedFormat != null:
return avatarUnsupportedFormat(_that);case CoreError_AvatarUnavailable() when avatarUnavailable != null:
return avatarUnavailable(_that);case CoreError_ImageTooLarge() when imageTooLarge != null:
return imageTooLarge(_that);case CoreError_ImageUnsupportedFormat() when imageUnsupportedFormat != null:
return imageUnsupportedFormat(_that);case CoreError_ExternalImageConfirmationRequired() when externalImageConfirmationRequired != null:
return externalImageConfirmationRequired(_that);case CoreError_CloudCdkInvalid() when cloudCdkInvalid != null:
return cloudCdkInvalid(_that);case CoreError_CloudCdkExpired() when cloudCdkExpired != null:
return cloudCdkExpired(_that);case CoreError_CloudCdkBlocked() when cloudCdkBlocked != null:
return cloudCdkBlocked(_that);case CoreError_CloudQuotaExceeded() when cloudQuotaExceeded != null:
return cloudQuotaExceeded(_that);case CoreError_CloudDailyIpLimit() when cloudDailyIpLimit != null:
return cloudDailyIpLimit(_that);case CoreError_CloudContentBlocked() when cloudContentBlocked != null:
return cloudContentBlocked(_that);case CoreError_FileAlreadyExists() when fileAlreadyExists != null:
return fileAlreadyExists(_that);case CoreError_FileNotFound() when fileNotFound != null:
return fileNotFound(_that);case CoreError_FilePermissionDenied() when filePermissionDenied != null:
return filePermissionDenied(_that);case CoreError_FileQuotaExceeded() when fileQuotaExceeded != null:
return fileQuotaExceeded(_that);case CoreError_FileInvalidPath() when fileInvalidPath != null:
return fileInvalidPath(_that);case CoreError_ScreenShareUnsupported() when screenShareUnsupported != null:
return screenShareUnsupported(_that);case CoreError_OperationUnsupported() when operationUnsupported != null:
return operationUnsupported(_that);case CoreError_PermissionDenied() when permissionDenied != null:
return permissionDenied(_that);case CoreError_MemberUnavailable() when memberUnavailable != null:
return memberUnavailable(_that);case CoreError_GroupUnavailable() when groupUnavailable != null:
return groupUnavailable(_that);case CoreError_OperationFailed() when operationFailed != null:
return operationFailed(_that);case CoreError_TransferCancelled() when transferCancelled != null:
return transferCancelled(_that);case CoreError_SoundCueTooLarge() when soundCueTooLarge != null:
return soundCueTooLarge(_that);case CoreError_SoundCueTooLong() when soundCueTooLong != null:
return soundCueTooLong(_that);case CoreError_SoundCueUnsupportedFormat() when soundCueUnsupportedFormat != null:
return soundCueUnsupportedFormat(_that);case CoreError_Internal() when internal != null:
return internal(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String message)?  invalidAddress,TResult Function( String message)?  blockedAddress,TResult Function( String message)?  connection,TResult Function( String message)?  timeout,TResult Function()?  connectCancelled,TResult Function()?  connectRejected,TResult Function()?  identityUpgradeStarted,TResult Function()?  invalidParameterSize,TResult Function( String message)?  serverPasswordRequired,TResult Function( String message)?  channelPasswordRequired,TResult Function( String message)?  privilegeKeyInvalid,TResult Function( String message)?  privilegeKeyPermissionDenied,TResult Function( String message)?  secretsLocked,TResult Function( String message)?  identityStoreLocked,TResult Function()?  identityNotFound,TResult Function()?  identityCorrupted,TResult Function( String existingId)?  identityAlreadyExists,TResult Function()?  identityInUse,TResult Function()?  identityIsLast,TResult Function()?  identityUpgrading,TResult Function( int maxBytes)?  identityImportTooLarge,TResult Function()?  identityImportInvalid,TResult Function()?  identityImportReadFailed,TResult Function( int? maxBytes)?  avatarTooLarge,TResult Function()?  avatarPermissionDenied,TResult Function()?  avatarUnsupportedFormat,TResult Function()?  avatarUnavailable,TResult Function( int maxBytes)?  imageTooLarge,TResult Function()?  imageUnsupportedFormat,TResult Function()?  externalImageConfirmationRequired,TResult Function()?  cloudCdkInvalid,TResult Function()?  cloudCdkExpired,TResult Function()?  cloudCdkBlocked,TResult Function( int? resetsAt)?  cloudQuotaExceeded,TResult Function( int? resetsAt)?  cloudDailyIpLimit,TResult Function()?  cloudContentBlocked,TResult Function()?  fileAlreadyExists,TResult Function()?  fileNotFound,TResult Function()?  filePermissionDenied,TResult Function()?  fileQuotaExceeded,TResult Function()?  fileInvalidPath,TResult Function()?  screenShareUnsupported,TResult Function()?  operationUnsupported,TResult Function()?  permissionDenied,TResult Function()?  memberUnavailable,TResult Function()?  groupUnavailable,TResult Function()?  operationFailed,TResult Function()?  transferCancelled,TResult Function( int maxBytes)?  soundCueTooLarge,TResult Function( int maxSecs)?  soundCueTooLong,TResult Function()?  soundCueUnsupportedFormat,TResult Function( String message)?  internal,required TResult orElse(),}) {final _that = this;
switch (_that) {
case CoreError_InvalidAddress() when invalidAddress != null:
return invalidAddress(_that.message);case CoreError_BlockedAddress() when blockedAddress != null:
return blockedAddress(_that.message);case CoreError_Connection() when connection != null:
return connection(_that.message);case CoreError_Timeout() when timeout != null:
return timeout(_that.message);case CoreError_ConnectCancelled() when connectCancelled != null:
return connectCancelled();case CoreError_ConnectRejected() when connectRejected != null:
return connectRejected();case CoreError_IdentityUpgradeStarted() when identityUpgradeStarted != null:
return identityUpgradeStarted();case CoreError_InvalidParameterSize() when invalidParameterSize != null:
return invalidParameterSize();case CoreError_ServerPasswordRequired() when serverPasswordRequired != null:
return serverPasswordRequired(_that.message);case CoreError_ChannelPasswordRequired() when channelPasswordRequired != null:
return channelPasswordRequired(_that.message);case CoreError_PrivilegeKeyInvalid() when privilegeKeyInvalid != null:
return privilegeKeyInvalid(_that.message);case CoreError_PrivilegeKeyPermissionDenied() when privilegeKeyPermissionDenied != null:
return privilegeKeyPermissionDenied(_that.message);case CoreError_SecretsLocked() when secretsLocked != null:
return secretsLocked(_that.message);case CoreError_IdentityStoreLocked() when identityStoreLocked != null:
return identityStoreLocked(_that.message);case CoreError_IdentityNotFound() when identityNotFound != null:
return identityNotFound();case CoreError_IdentityCorrupted() when identityCorrupted != null:
return identityCorrupted();case CoreError_IdentityAlreadyExists() when identityAlreadyExists != null:
return identityAlreadyExists(_that.existingId);case CoreError_IdentityInUse() when identityInUse != null:
return identityInUse();case CoreError_IdentityIsLast() when identityIsLast != null:
return identityIsLast();case CoreError_IdentityUpgrading() when identityUpgrading != null:
return identityUpgrading();case CoreError_IdentityImportTooLarge() when identityImportTooLarge != null:
return identityImportTooLarge(_that.maxBytes);case CoreError_IdentityImportInvalid() when identityImportInvalid != null:
return identityImportInvalid();case CoreError_IdentityImportReadFailed() when identityImportReadFailed != null:
return identityImportReadFailed();case CoreError_AvatarTooLarge() when avatarTooLarge != null:
return avatarTooLarge(_that.maxBytes);case CoreError_AvatarPermissionDenied() when avatarPermissionDenied != null:
return avatarPermissionDenied();case CoreError_AvatarUnsupportedFormat() when avatarUnsupportedFormat != null:
return avatarUnsupportedFormat();case CoreError_AvatarUnavailable() when avatarUnavailable != null:
return avatarUnavailable();case CoreError_ImageTooLarge() when imageTooLarge != null:
return imageTooLarge(_that.maxBytes);case CoreError_ImageUnsupportedFormat() when imageUnsupportedFormat != null:
return imageUnsupportedFormat();case CoreError_ExternalImageConfirmationRequired() when externalImageConfirmationRequired != null:
return externalImageConfirmationRequired();case CoreError_CloudCdkInvalid() when cloudCdkInvalid != null:
return cloudCdkInvalid();case CoreError_CloudCdkExpired() when cloudCdkExpired != null:
return cloudCdkExpired();case CoreError_CloudCdkBlocked() when cloudCdkBlocked != null:
return cloudCdkBlocked();case CoreError_CloudQuotaExceeded() when cloudQuotaExceeded != null:
return cloudQuotaExceeded(_that.resetsAt);case CoreError_CloudDailyIpLimit() when cloudDailyIpLimit != null:
return cloudDailyIpLimit(_that.resetsAt);case CoreError_CloudContentBlocked() when cloudContentBlocked != null:
return cloudContentBlocked();case CoreError_FileAlreadyExists() when fileAlreadyExists != null:
return fileAlreadyExists();case CoreError_FileNotFound() when fileNotFound != null:
return fileNotFound();case CoreError_FilePermissionDenied() when filePermissionDenied != null:
return filePermissionDenied();case CoreError_FileQuotaExceeded() when fileQuotaExceeded != null:
return fileQuotaExceeded();case CoreError_FileInvalidPath() when fileInvalidPath != null:
return fileInvalidPath();case CoreError_ScreenShareUnsupported() when screenShareUnsupported != null:
return screenShareUnsupported();case CoreError_OperationUnsupported() when operationUnsupported != null:
return operationUnsupported();case CoreError_PermissionDenied() when permissionDenied != null:
return permissionDenied();case CoreError_MemberUnavailable() when memberUnavailable != null:
return memberUnavailable();case CoreError_GroupUnavailable() when groupUnavailable != null:
return groupUnavailable();case CoreError_OperationFailed() when operationFailed != null:
return operationFailed();case CoreError_TransferCancelled() when transferCancelled != null:
return transferCancelled();case CoreError_SoundCueTooLarge() when soundCueTooLarge != null:
return soundCueTooLarge(_that.maxBytes);case CoreError_SoundCueTooLong() when soundCueTooLong != null:
return soundCueTooLong(_that.maxSecs);case CoreError_SoundCueUnsupportedFormat() when soundCueUnsupportedFormat != null:
return soundCueUnsupportedFormat();case CoreError_Internal() when internal != null:
return internal(_that.message);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String message)  invalidAddress,required TResult Function( String message)  blockedAddress,required TResult Function( String message)  connection,required TResult Function( String message)  timeout,required TResult Function()  connectCancelled,required TResult Function()  connectRejected,required TResult Function()  identityUpgradeStarted,required TResult Function()  invalidParameterSize,required TResult Function( String message)  serverPasswordRequired,required TResult Function( String message)  channelPasswordRequired,required TResult Function( String message)  privilegeKeyInvalid,required TResult Function( String message)  privilegeKeyPermissionDenied,required TResult Function( String message)  secretsLocked,required TResult Function( String message)  identityStoreLocked,required TResult Function()  identityNotFound,required TResult Function()  identityCorrupted,required TResult Function( String existingId)  identityAlreadyExists,required TResult Function()  identityInUse,required TResult Function()  identityIsLast,required TResult Function()  identityUpgrading,required TResult Function( int maxBytes)  identityImportTooLarge,required TResult Function()  identityImportInvalid,required TResult Function()  identityImportReadFailed,required TResult Function( int? maxBytes)  avatarTooLarge,required TResult Function()  avatarPermissionDenied,required TResult Function()  avatarUnsupportedFormat,required TResult Function()  avatarUnavailable,required TResult Function( int maxBytes)  imageTooLarge,required TResult Function()  imageUnsupportedFormat,required TResult Function()  externalImageConfirmationRequired,required TResult Function()  cloudCdkInvalid,required TResult Function()  cloudCdkExpired,required TResult Function()  cloudCdkBlocked,required TResult Function( int? resetsAt)  cloudQuotaExceeded,required TResult Function( int? resetsAt)  cloudDailyIpLimit,required TResult Function()  cloudContentBlocked,required TResult Function()  fileAlreadyExists,required TResult Function()  fileNotFound,required TResult Function()  filePermissionDenied,required TResult Function()  fileQuotaExceeded,required TResult Function()  fileInvalidPath,required TResult Function()  screenShareUnsupported,required TResult Function()  operationUnsupported,required TResult Function()  permissionDenied,required TResult Function()  memberUnavailable,required TResult Function()  groupUnavailable,required TResult Function()  operationFailed,required TResult Function()  transferCancelled,required TResult Function( int maxBytes)  soundCueTooLarge,required TResult Function( int maxSecs)  soundCueTooLong,required TResult Function()  soundCueUnsupportedFormat,required TResult Function( String message)  internal,}) {final _that = this;
switch (_that) {
case CoreError_InvalidAddress():
return invalidAddress(_that.message);case CoreError_BlockedAddress():
return blockedAddress(_that.message);case CoreError_Connection():
return connection(_that.message);case CoreError_Timeout():
return timeout(_that.message);case CoreError_ConnectCancelled():
return connectCancelled();case CoreError_ConnectRejected():
return connectRejected();case CoreError_IdentityUpgradeStarted():
return identityUpgradeStarted();case CoreError_InvalidParameterSize():
return invalidParameterSize();case CoreError_ServerPasswordRequired():
return serverPasswordRequired(_that.message);case CoreError_ChannelPasswordRequired():
return channelPasswordRequired(_that.message);case CoreError_PrivilegeKeyInvalid():
return privilegeKeyInvalid(_that.message);case CoreError_PrivilegeKeyPermissionDenied():
return privilegeKeyPermissionDenied(_that.message);case CoreError_SecretsLocked():
return secretsLocked(_that.message);case CoreError_IdentityStoreLocked():
return identityStoreLocked(_that.message);case CoreError_IdentityNotFound():
return identityNotFound();case CoreError_IdentityCorrupted():
return identityCorrupted();case CoreError_IdentityAlreadyExists():
return identityAlreadyExists(_that.existingId);case CoreError_IdentityInUse():
return identityInUse();case CoreError_IdentityIsLast():
return identityIsLast();case CoreError_IdentityUpgrading():
return identityUpgrading();case CoreError_IdentityImportTooLarge():
return identityImportTooLarge(_that.maxBytes);case CoreError_IdentityImportInvalid():
return identityImportInvalid();case CoreError_IdentityImportReadFailed():
return identityImportReadFailed();case CoreError_AvatarTooLarge():
return avatarTooLarge(_that.maxBytes);case CoreError_AvatarPermissionDenied():
return avatarPermissionDenied();case CoreError_AvatarUnsupportedFormat():
return avatarUnsupportedFormat();case CoreError_AvatarUnavailable():
return avatarUnavailable();case CoreError_ImageTooLarge():
return imageTooLarge(_that.maxBytes);case CoreError_ImageUnsupportedFormat():
return imageUnsupportedFormat();case CoreError_ExternalImageConfirmationRequired():
return externalImageConfirmationRequired();case CoreError_CloudCdkInvalid():
return cloudCdkInvalid();case CoreError_CloudCdkExpired():
return cloudCdkExpired();case CoreError_CloudCdkBlocked():
return cloudCdkBlocked();case CoreError_CloudQuotaExceeded():
return cloudQuotaExceeded(_that.resetsAt);case CoreError_CloudDailyIpLimit():
return cloudDailyIpLimit(_that.resetsAt);case CoreError_CloudContentBlocked():
return cloudContentBlocked();case CoreError_FileAlreadyExists():
return fileAlreadyExists();case CoreError_FileNotFound():
return fileNotFound();case CoreError_FilePermissionDenied():
return filePermissionDenied();case CoreError_FileQuotaExceeded():
return fileQuotaExceeded();case CoreError_FileInvalidPath():
return fileInvalidPath();case CoreError_ScreenShareUnsupported():
return screenShareUnsupported();case CoreError_OperationUnsupported():
return operationUnsupported();case CoreError_PermissionDenied():
return permissionDenied();case CoreError_MemberUnavailable():
return memberUnavailable();case CoreError_GroupUnavailable():
return groupUnavailable();case CoreError_OperationFailed():
return operationFailed();case CoreError_TransferCancelled():
return transferCancelled();case CoreError_SoundCueTooLarge():
return soundCueTooLarge(_that.maxBytes);case CoreError_SoundCueTooLong():
return soundCueTooLong(_that.maxSecs);case CoreError_SoundCueUnsupportedFormat():
return soundCueUnsupportedFormat();case CoreError_Internal():
return internal(_that.message);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String message)?  invalidAddress,TResult? Function( String message)?  blockedAddress,TResult? Function( String message)?  connection,TResult? Function( String message)?  timeout,TResult? Function()?  connectCancelled,TResult? Function()?  connectRejected,TResult? Function()?  identityUpgradeStarted,TResult? Function()?  invalidParameterSize,TResult? Function( String message)?  serverPasswordRequired,TResult? Function( String message)?  channelPasswordRequired,TResult? Function( String message)?  privilegeKeyInvalid,TResult? Function( String message)?  privilegeKeyPermissionDenied,TResult? Function( String message)?  secretsLocked,TResult? Function( String message)?  identityStoreLocked,TResult? Function()?  identityNotFound,TResult? Function()?  identityCorrupted,TResult? Function( String existingId)?  identityAlreadyExists,TResult? Function()?  identityInUse,TResult? Function()?  identityIsLast,TResult? Function()?  identityUpgrading,TResult? Function( int maxBytes)?  identityImportTooLarge,TResult? Function()?  identityImportInvalid,TResult? Function()?  identityImportReadFailed,TResult? Function( int? maxBytes)?  avatarTooLarge,TResult? Function()?  avatarPermissionDenied,TResult? Function()?  avatarUnsupportedFormat,TResult? Function()?  avatarUnavailable,TResult? Function( int maxBytes)?  imageTooLarge,TResult? Function()?  imageUnsupportedFormat,TResult? Function()?  externalImageConfirmationRequired,TResult? Function()?  cloudCdkInvalid,TResult? Function()?  cloudCdkExpired,TResult? Function()?  cloudCdkBlocked,TResult? Function( int? resetsAt)?  cloudQuotaExceeded,TResult? Function( int? resetsAt)?  cloudDailyIpLimit,TResult? Function()?  cloudContentBlocked,TResult? Function()?  fileAlreadyExists,TResult? Function()?  fileNotFound,TResult? Function()?  filePermissionDenied,TResult? Function()?  fileQuotaExceeded,TResult? Function()?  fileInvalidPath,TResult? Function()?  screenShareUnsupported,TResult? Function()?  operationUnsupported,TResult? Function()?  permissionDenied,TResult? Function()?  memberUnavailable,TResult? Function()?  groupUnavailable,TResult? Function()?  operationFailed,TResult? Function()?  transferCancelled,TResult? Function( int maxBytes)?  soundCueTooLarge,TResult? Function( int maxSecs)?  soundCueTooLong,TResult? Function()?  soundCueUnsupportedFormat,TResult? Function( String message)?  internal,}) {final _that = this;
switch (_that) {
case CoreError_InvalidAddress() when invalidAddress != null:
return invalidAddress(_that.message);case CoreError_BlockedAddress() when blockedAddress != null:
return blockedAddress(_that.message);case CoreError_Connection() when connection != null:
return connection(_that.message);case CoreError_Timeout() when timeout != null:
return timeout(_that.message);case CoreError_ConnectCancelled() when connectCancelled != null:
return connectCancelled();case CoreError_ConnectRejected() when connectRejected != null:
return connectRejected();case CoreError_IdentityUpgradeStarted() when identityUpgradeStarted != null:
return identityUpgradeStarted();case CoreError_InvalidParameterSize() when invalidParameterSize != null:
return invalidParameterSize();case CoreError_ServerPasswordRequired() when serverPasswordRequired != null:
return serverPasswordRequired(_that.message);case CoreError_ChannelPasswordRequired() when channelPasswordRequired != null:
return channelPasswordRequired(_that.message);case CoreError_PrivilegeKeyInvalid() when privilegeKeyInvalid != null:
return privilegeKeyInvalid(_that.message);case CoreError_PrivilegeKeyPermissionDenied() when privilegeKeyPermissionDenied != null:
return privilegeKeyPermissionDenied(_that.message);case CoreError_SecretsLocked() when secretsLocked != null:
return secretsLocked(_that.message);case CoreError_IdentityStoreLocked() when identityStoreLocked != null:
return identityStoreLocked(_that.message);case CoreError_IdentityNotFound() when identityNotFound != null:
return identityNotFound();case CoreError_IdentityCorrupted() when identityCorrupted != null:
return identityCorrupted();case CoreError_IdentityAlreadyExists() when identityAlreadyExists != null:
return identityAlreadyExists(_that.existingId);case CoreError_IdentityInUse() when identityInUse != null:
return identityInUse();case CoreError_IdentityIsLast() when identityIsLast != null:
return identityIsLast();case CoreError_IdentityUpgrading() when identityUpgrading != null:
return identityUpgrading();case CoreError_IdentityImportTooLarge() when identityImportTooLarge != null:
return identityImportTooLarge(_that.maxBytes);case CoreError_IdentityImportInvalid() when identityImportInvalid != null:
return identityImportInvalid();case CoreError_IdentityImportReadFailed() when identityImportReadFailed != null:
return identityImportReadFailed();case CoreError_AvatarTooLarge() when avatarTooLarge != null:
return avatarTooLarge(_that.maxBytes);case CoreError_AvatarPermissionDenied() when avatarPermissionDenied != null:
return avatarPermissionDenied();case CoreError_AvatarUnsupportedFormat() when avatarUnsupportedFormat != null:
return avatarUnsupportedFormat();case CoreError_AvatarUnavailable() when avatarUnavailable != null:
return avatarUnavailable();case CoreError_ImageTooLarge() when imageTooLarge != null:
return imageTooLarge(_that.maxBytes);case CoreError_ImageUnsupportedFormat() when imageUnsupportedFormat != null:
return imageUnsupportedFormat();case CoreError_ExternalImageConfirmationRequired() when externalImageConfirmationRequired != null:
return externalImageConfirmationRequired();case CoreError_CloudCdkInvalid() when cloudCdkInvalid != null:
return cloudCdkInvalid();case CoreError_CloudCdkExpired() when cloudCdkExpired != null:
return cloudCdkExpired();case CoreError_CloudCdkBlocked() when cloudCdkBlocked != null:
return cloudCdkBlocked();case CoreError_CloudQuotaExceeded() when cloudQuotaExceeded != null:
return cloudQuotaExceeded(_that.resetsAt);case CoreError_CloudDailyIpLimit() when cloudDailyIpLimit != null:
return cloudDailyIpLimit(_that.resetsAt);case CoreError_CloudContentBlocked() when cloudContentBlocked != null:
return cloudContentBlocked();case CoreError_FileAlreadyExists() when fileAlreadyExists != null:
return fileAlreadyExists();case CoreError_FileNotFound() when fileNotFound != null:
return fileNotFound();case CoreError_FilePermissionDenied() when filePermissionDenied != null:
return filePermissionDenied();case CoreError_FileQuotaExceeded() when fileQuotaExceeded != null:
return fileQuotaExceeded();case CoreError_FileInvalidPath() when fileInvalidPath != null:
return fileInvalidPath();case CoreError_ScreenShareUnsupported() when screenShareUnsupported != null:
return screenShareUnsupported();case CoreError_OperationUnsupported() when operationUnsupported != null:
return operationUnsupported();case CoreError_PermissionDenied() when permissionDenied != null:
return permissionDenied();case CoreError_MemberUnavailable() when memberUnavailable != null:
return memberUnavailable();case CoreError_GroupUnavailable() when groupUnavailable != null:
return groupUnavailable();case CoreError_OperationFailed() when operationFailed != null:
return operationFailed();case CoreError_TransferCancelled() when transferCancelled != null:
return transferCancelled();case CoreError_SoundCueTooLarge() when soundCueTooLarge != null:
return soundCueTooLarge(_that.maxBytes);case CoreError_SoundCueTooLong() when soundCueTooLong != null:
return soundCueTooLong(_that.maxSecs);case CoreError_SoundCueUnsupportedFormat() when soundCueUnsupportedFormat != null:
return soundCueUnsupportedFormat();case CoreError_Internal() when internal != null:
return internal(_that.message);case _:
  return null;

}
}

}

/// @nodoc


class CoreError_InvalidAddress extends CoreError {
  const CoreError_InvalidAddress({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_InvalidAddressCopyWith<CoreError_InvalidAddress> get copyWith => _$CoreError_InvalidAddressCopyWithImpl<CoreError_InvalidAddress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_InvalidAddress&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.invalidAddress(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_InvalidAddressCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_InvalidAddressCopyWith(CoreError_InvalidAddress value, $Res Function(CoreError_InvalidAddress) _then) = _$CoreError_InvalidAddressCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_InvalidAddressCopyWithImpl<$Res>
    implements $CoreError_InvalidAddressCopyWith<$Res> {
  _$CoreError_InvalidAddressCopyWithImpl(this._self, this._then);

  final CoreError_InvalidAddress _self;
  final $Res Function(CoreError_InvalidAddress) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_InvalidAddress(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_BlockedAddress extends CoreError {
  const CoreError_BlockedAddress({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_BlockedAddressCopyWith<CoreError_BlockedAddress> get copyWith => _$CoreError_BlockedAddressCopyWithImpl<CoreError_BlockedAddress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_BlockedAddress&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.blockedAddress(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_BlockedAddressCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_BlockedAddressCopyWith(CoreError_BlockedAddress value, $Res Function(CoreError_BlockedAddress) _then) = _$CoreError_BlockedAddressCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_BlockedAddressCopyWithImpl<$Res>
    implements $CoreError_BlockedAddressCopyWith<$Res> {
  _$CoreError_BlockedAddressCopyWithImpl(this._self, this._then);

  final CoreError_BlockedAddress _self;
  final $Res Function(CoreError_BlockedAddress) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_BlockedAddress(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_Connection extends CoreError {
  const CoreError_Connection({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_ConnectionCopyWith<CoreError_Connection> get copyWith => _$CoreError_ConnectionCopyWithImpl<CoreError_Connection>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_Connection&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.connection(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_ConnectionCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_ConnectionCopyWith(CoreError_Connection value, $Res Function(CoreError_Connection) _then) = _$CoreError_ConnectionCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_ConnectionCopyWithImpl<$Res>
    implements $CoreError_ConnectionCopyWith<$Res> {
  _$CoreError_ConnectionCopyWithImpl(this._self, this._then);

  final CoreError_Connection _self;
  final $Res Function(CoreError_Connection) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_Connection(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_Timeout extends CoreError {
  const CoreError_Timeout({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_TimeoutCopyWith<CoreError_Timeout> get copyWith => _$CoreError_TimeoutCopyWithImpl<CoreError_Timeout>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_Timeout&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.timeout(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_TimeoutCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_TimeoutCopyWith(CoreError_Timeout value, $Res Function(CoreError_Timeout) _then) = _$CoreError_TimeoutCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_TimeoutCopyWithImpl<$Res>
    implements $CoreError_TimeoutCopyWith<$Res> {
  _$CoreError_TimeoutCopyWithImpl(this._self, this._then);

  final CoreError_Timeout _self;
  final $Res Function(CoreError_Timeout) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_Timeout(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_ConnectCancelled extends CoreError {
  const CoreError_ConnectCancelled(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ConnectCancelled);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.connectCancelled()';
}


}




/// @nodoc


class CoreError_ConnectRejected extends CoreError {
  const CoreError_ConnectRejected(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ConnectRejected);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.connectRejected()';
}


}




/// @nodoc


class CoreError_IdentityUpgradeStarted extends CoreError {
  const CoreError_IdentityUpgradeStarted(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityUpgradeStarted);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityUpgradeStarted()';
}


}




/// @nodoc


class CoreError_InvalidParameterSize extends CoreError {
  const CoreError_InvalidParameterSize(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_InvalidParameterSize);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.invalidParameterSize()';
}


}




/// @nodoc


class CoreError_ServerPasswordRequired extends CoreError {
  const CoreError_ServerPasswordRequired({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_ServerPasswordRequiredCopyWith<CoreError_ServerPasswordRequired> get copyWith => _$CoreError_ServerPasswordRequiredCopyWithImpl<CoreError_ServerPasswordRequired>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ServerPasswordRequired&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.serverPasswordRequired(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_ServerPasswordRequiredCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_ServerPasswordRequiredCopyWith(CoreError_ServerPasswordRequired value, $Res Function(CoreError_ServerPasswordRequired) _then) = _$CoreError_ServerPasswordRequiredCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_ServerPasswordRequiredCopyWithImpl<$Res>
    implements $CoreError_ServerPasswordRequiredCopyWith<$Res> {
  _$CoreError_ServerPasswordRequiredCopyWithImpl(this._self, this._then);

  final CoreError_ServerPasswordRequired _self;
  final $Res Function(CoreError_ServerPasswordRequired) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_ServerPasswordRequired(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_ChannelPasswordRequired extends CoreError {
  const CoreError_ChannelPasswordRequired({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_ChannelPasswordRequiredCopyWith<CoreError_ChannelPasswordRequired> get copyWith => _$CoreError_ChannelPasswordRequiredCopyWithImpl<CoreError_ChannelPasswordRequired>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ChannelPasswordRequired&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.channelPasswordRequired(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_ChannelPasswordRequiredCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_ChannelPasswordRequiredCopyWith(CoreError_ChannelPasswordRequired value, $Res Function(CoreError_ChannelPasswordRequired) _then) = _$CoreError_ChannelPasswordRequiredCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_ChannelPasswordRequiredCopyWithImpl<$Res>
    implements $CoreError_ChannelPasswordRequiredCopyWith<$Res> {
  _$CoreError_ChannelPasswordRequiredCopyWithImpl(this._self, this._then);

  final CoreError_ChannelPasswordRequired _self;
  final $Res Function(CoreError_ChannelPasswordRequired) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_ChannelPasswordRequired(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_PrivilegeKeyInvalid extends CoreError {
  const CoreError_PrivilegeKeyInvalid({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_PrivilegeKeyInvalidCopyWith<CoreError_PrivilegeKeyInvalid> get copyWith => _$CoreError_PrivilegeKeyInvalidCopyWithImpl<CoreError_PrivilegeKeyInvalid>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_PrivilegeKeyInvalid&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.privilegeKeyInvalid(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_PrivilegeKeyInvalidCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_PrivilegeKeyInvalidCopyWith(CoreError_PrivilegeKeyInvalid value, $Res Function(CoreError_PrivilegeKeyInvalid) _then) = _$CoreError_PrivilegeKeyInvalidCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_PrivilegeKeyInvalidCopyWithImpl<$Res>
    implements $CoreError_PrivilegeKeyInvalidCopyWith<$Res> {
  _$CoreError_PrivilegeKeyInvalidCopyWithImpl(this._self, this._then);

  final CoreError_PrivilegeKeyInvalid _self;
  final $Res Function(CoreError_PrivilegeKeyInvalid) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_PrivilegeKeyInvalid(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_PrivilegeKeyPermissionDenied extends CoreError {
  const CoreError_PrivilegeKeyPermissionDenied({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_PrivilegeKeyPermissionDeniedCopyWith<CoreError_PrivilegeKeyPermissionDenied> get copyWith => _$CoreError_PrivilegeKeyPermissionDeniedCopyWithImpl<CoreError_PrivilegeKeyPermissionDenied>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_PrivilegeKeyPermissionDenied&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.privilegeKeyPermissionDenied(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_PrivilegeKeyPermissionDeniedCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_PrivilegeKeyPermissionDeniedCopyWith(CoreError_PrivilegeKeyPermissionDenied value, $Res Function(CoreError_PrivilegeKeyPermissionDenied) _then) = _$CoreError_PrivilegeKeyPermissionDeniedCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_PrivilegeKeyPermissionDeniedCopyWithImpl<$Res>
    implements $CoreError_PrivilegeKeyPermissionDeniedCopyWith<$Res> {
  _$CoreError_PrivilegeKeyPermissionDeniedCopyWithImpl(this._self, this._then);

  final CoreError_PrivilegeKeyPermissionDenied _self;
  final $Res Function(CoreError_PrivilegeKeyPermissionDenied) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_PrivilegeKeyPermissionDenied(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_SecretsLocked extends CoreError {
  const CoreError_SecretsLocked({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_SecretsLockedCopyWith<CoreError_SecretsLocked> get copyWith => _$CoreError_SecretsLockedCopyWithImpl<CoreError_SecretsLocked>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_SecretsLocked&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.secretsLocked(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_SecretsLockedCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_SecretsLockedCopyWith(CoreError_SecretsLocked value, $Res Function(CoreError_SecretsLocked) _then) = _$CoreError_SecretsLockedCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_SecretsLockedCopyWithImpl<$Res>
    implements $CoreError_SecretsLockedCopyWith<$Res> {
  _$CoreError_SecretsLockedCopyWithImpl(this._self, this._then);

  final CoreError_SecretsLocked _self;
  final $Res Function(CoreError_SecretsLocked) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_SecretsLocked(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_IdentityStoreLocked extends CoreError {
  const CoreError_IdentityStoreLocked({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_IdentityStoreLockedCopyWith<CoreError_IdentityStoreLocked> get copyWith => _$CoreError_IdentityStoreLockedCopyWithImpl<CoreError_IdentityStoreLocked>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityStoreLocked&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.identityStoreLocked(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_IdentityStoreLockedCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_IdentityStoreLockedCopyWith(CoreError_IdentityStoreLocked value, $Res Function(CoreError_IdentityStoreLocked) _then) = _$CoreError_IdentityStoreLockedCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_IdentityStoreLockedCopyWithImpl<$Res>
    implements $CoreError_IdentityStoreLockedCopyWith<$Res> {
  _$CoreError_IdentityStoreLockedCopyWithImpl(this._self, this._then);

  final CoreError_IdentityStoreLocked _self;
  final $Res Function(CoreError_IdentityStoreLocked) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_IdentityStoreLocked(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_IdentityNotFound extends CoreError {
  const CoreError_IdentityNotFound(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityNotFound);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityNotFound()';
}


}




/// @nodoc


class CoreError_IdentityCorrupted extends CoreError {
  const CoreError_IdentityCorrupted(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityCorrupted);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityCorrupted()';
}


}




/// @nodoc


class CoreError_IdentityAlreadyExists extends CoreError {
  const CoreError_IdentityAlreadyExists({required this.existingId}): super._();
  

 final  String existingId;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_IdentityAlreadyExistsCopyWith<CoreError_IdentityAlreadyExists> get copyWith => _$CoreError_IdentityAlreadyExistsCopyWithImpl<CoreError_IdentityAlreadyExists>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityAlreadyExists&&(identical(other.existingId, existingId) || other.existingId == existingId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,existingId);
}

@override
String toString() {
    return 'CoreError.identityAlreadyExists(existingId: $existingId)';
}


}

/// @nodoc
abstract mixin class $CoreError_IdentityAlreadyExistsCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_IdentityAlreadyExistsCopyWith(CoreError_IdentityAlreadyExists value, $Res Function(CoreError_IdentityAlreadyExists) _then) = _$CoreError_IdentityAlreadyExistsCopyWithImpl;
@useResult
$Res call({
 String existingId
});




}
/// @nodoc
class _$CoreError_IdentityAlreadyExistsCopyWithImpl<$Res>
    implements $CoreError_IdentityAlreadyExistsCopyWith<$Res> {
  _$CoreError_IdentityAlreadyExistsCopyWithImpl(this._self, this._then);

  final CoreError_IdentityAlreadyExists _self;
  final $Res Function(CoreError_IdentityAlreadyExists) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? existingId = null,}) {
  return _then(CoreError_IdentityAlreadyExists(
existingId: null == existingId ? _self.existingId : existingId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreError_IdentityInUse extends CoreError {
  const CoreError_IdentityInUse(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityInUse);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityInUse()';
}


}




/// @nodoc


class CoreError_IdentityIsLast extends CoreError {
  const CoreError_IdentityIsLast(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityIsLast);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityIsLast()';
}


}




/// @nodoc


class CoreError_IdentityUpgrading extends CoreError {
  const CoreError_IdentityUpgrading(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityUpgrading);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityUpgrading()';
}


}




/// @nodoc


class CoreError_IdentityImportTooLarge extends CoreError {
  const CoreError_IdentityImportTooLarge({required this.maxBytes}): super._();
  

 final  int maxBytes;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_IdentityImportTooLargeCopyWith<CoreError_IdentityImportTooLarge> get copyWith => _$CoreError_IdentityImportTooLargeCopyWithImpl<CoreError_IdentityImportTooLarge>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityImportTooLarge&&(identical(other.maxBytes, maxBytes) || other.maxBytes == maxBytes));
}


@override
int get hashCode {
    return Object.hash(runtimeType,maxBytes);
}

@override
String toString() {
    return 'CoreError.identityImportTooLarge(maxBytes: $maxBytes)';
}


}

/// @nodoc
abstract mixin class $CoreError_IdentityImportTooLargeCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_IdentityImportTooLargeCopyWith(CoreError_IdentityImportTooLarge value, $Res Function(CoreError_IdentityImportTooLarge) _then) = _$CoreError_IdentityImportTooLargeCopyWithImpl;
@useResult
$Res call({
 int maxBytes
});




}
/// @nodoc
class _$CoreError_IdentityImportTooLargeCopyWithImpl<$Res>
    implements $CoreError_IdentityImportTooLargeCopyWith<$Res> {
  _$CoreError_IdentityImportTooLargeCopyWithImpl(this._self, this._then);

  final CoreError_IdentityImportTooLarge _self;
  final $Res Function(CoreError_IdentityImportTooLarge) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? maxBytes = null,}) {
  return _then(CoreError_IdentityImportTooLarge(
maxBytes: null == maxBytes ? _self.maxBytes : maxBytes // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreError_IdentityImportInvalid extends CoreError {
  const CoreError_IdentityImportInvalid(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityImportInvalid);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityImportInvalid()';
}


}




/// @nodoc


class CoreError_IdentityImportReadFailed extends CoreError {
  const CoreError_IdentityImportReadFailed(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_IdentityImportReadFailed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.identityImportReadFailed()';
}


}




/// @nodoc


class CoreError_AvatarTooLarge extends CoreError {
  const CoreError_AvatarTooLarge({this.maxBytes}): super._();
  

 final  int? maxBytes;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_AvatarTooLargeCopyWith<CoreError_AvatarTooLarge> get copyWith => _$CoreError_AvatarTooLargeCopyWithImpl<CoreError_AvatarTooLarge>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_AvatarTooLarge&&(identical(other.maxBytes, maxBytes) || other.maxBytes == maxBytes));
}


@override
int get hashCode {
    return Object.hash(runtimeType,maxBytes);
}

@override
String toString() {
    return 'CoreError.avatarTooLarge(maxBytes: $maxBytes)';
}


}

/// @nodoc
abstract mixin class $CoreError_AvatarTooLargeCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_AvatarTooLargeCopyWith(CoreError_AvatarTooLarge value, $Res Function(CoreError_AvatarTooLarge) _then) = _$CoreError_AvatarTooLargeCopyWithImpl;
@useResult
$Res call({
 int? maxBytes
});




}
/// @nodoc
class _$CoreError_AvatarTooLargeCopyWithImpl<$Res>
    implements $CoreError_AvatarTooLargeCopyWith<$Res> {
  _$CoreError_AvatarTooLargeCopyWithImpl(this._self, this._then);

  final CoreError_AvatarTooLarge _self;
  final $Res Function(CoreError_AvatarTooLarge) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? maxBytes = freezed,}) {
  return _then(CoreError_AvatarTooLarge(
maxBytes: freezed == maxBytes ? _self.maxBytes : maxBytes // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class CoreError_AvatarPermissionDenied extends CoreError {
  const CoreError_AvatarPermissionDenied(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_AvatarPermissionDenied);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.avatarPermissionDenied()';
}


}




/// @nodoc


class CoreError_AvatarUnsupportedFormat extends CoreError {
  const CoreError_AvatarUnsupportedFormat(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_AvatarUnsupportedFormat);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.avatarUnsupportedFormat()';
}


}




/// @nodoc


class CoreError_AvatarUnavailable extends CoreError {
  const CoreError_AvatarUnavailable(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_AvatarUnavailable);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.avatarUnavailable()';
}


}




/// @nodoc


class CoreError_ImageTooLarge extends CoreError {
  const CoreError_ImageTooLarge({required this.maxBytes}): super._();
  

 final  int maxBytes;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_ImageTooLargeCopyWith<CoreError_ImageTooLarge> get copyWith => _$CoreError_ImageTooLargeCopyWithImpl<CoreError_ImageTooLarge>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ImageTooLarge&&(identical(other.maxBytes, maxBytes) || other.maxBytes == maxBytes));
}


@override
int get hashCode {
    return Object.hash(runtimeType,maxBytes);
}

@override
String toString() {
    return 'CoreError.imageTooLarge(maxBytes: $maxBytes)';
}


}

/// @nodoc
abstract mixin class $CoreError_ImageTooLargeCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_ImageTooLargeCopyWith(CoreError_ImageTooLarge value, $Res Function(CoreError_ImageTooLarge) _then) = _$CoreError_ImageTooLargeCopyWithImpl;
@useResult
$Res call({
 int maxBytes
});




}
/// @nodoc
class _$CoreError_ImageTooLargeCopyWithImpl<$Res>
    implements $CoreError_ImageTooLargeCopyWith<$Res> {
  _$CoreError_ImageTooLargeCopyWithImpl(this._self, this._then);

  final CoreError_ImageTooLarge _self;
  final $Res Function(CoreError_ImageTooLarge) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? maxBytes = null,}) {
  return _then(CoreError_ImageTooLarge(
maxBytes: null == maxBytes ? _self.maxBytes : maxBytes // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreError_ImageUnsupportedFormat extends CoreError {
  const CoreError_ImageUnsupportedFormat(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ImageUnsupportedFormat);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.imageUnsupportedFormat()';
}


}




/// @nodoc


class CoreError_ExternalImageConfirmationRequired extends CoreError {
  const CoreError_ExternalImageConfirmationRequired(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ExternalImageConfirmationRequired);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.externalImageConfirmationRequired()';
}


}




/// @nodoc


class CoreError_CloudCdkInvalid extends CoreError {
  const CoreError_CloudCdkInvalid(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_CloudCdkInvalid);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.cloudCdkInvalid()';
}


}




/// @nodoc


class CoreError_CloudCdkExpired extends CoreError {
  const CoreError_CloudCdkExpired(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_CloudCdkExpired);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.cloudCdkExpired()';
}


}




/// @nodoc


class CoreError_CloudCdkBlocked extends CoreError {
  const CoreError_CloudCdkBlocked(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_CloudCdkBlocked);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.cloudCdkBlocked()';
}


}




/// @nodoc


class CoreError_CloudQuotaExceeded extends CoreError {
  const CoreError_CloudQuotaExceeded({this.resetsAt}): super._();
  

 final  int? resetsAt;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_CloudQuotaExceededCopyWith<CoreError_CloudQuotaExceeded> get copyWith => _$CoreError_CloudQuotaExceededCopyWithImpl<CoreError_CloudQuotaExceeded>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_CloudQuotaExceeded&&(identical(other.resetsAt, resetsAt) || other.resetsAt == resetsAt));
}


@override
int get hashCode {
    return Object.hash(runtimeType,resetsAt);
}

@override
String toString() {
    return 'CoreError.cloudQuotaExceeded(resetsAt: $resetsAt)';
}


}

/// @nodoc
abstract mixin class $CoreError_CloudQuotaExceededCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_CloudQuotaExceededCopyWith(CoreError_CloudQuotaExceeded value, $Res Function(CoreError_CloudQuotaExceeded) _then) = _$CoreError_CloudQuotaExceededCopyWithImpl;
@useResult
$Res call({
 int? resetsAt
});




}
/// @nodoc
class _$CoreError_CloudQuotaExceededCopyWithImpl<$Res>
    implements $CoreError_CloudQuotaExceededCopyWith<$Res> {
  _$CoreError_CloudQuotaExceededCopyWithImpl(this._self, this._then);

  final CoreError_CloudQuotaExceeded _self;
  final $Res Function(CoreError_CloudQuotaExceeded) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? resetsAt = freezed,}) {
  return _then(CoreError_CloudQuotaExceeded(
resetsAt: freezed == resetsAt ? _self.resetsAt : resetsAt // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class CoreError_CloudDailyIpLimit extends CoreError {
  const CoreError_CloudDailyIpLimit({this.resetsAt}): super._();
  

 final  int? resetsAt;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_CloudDailyIpLimitCopyWith<CoreError_CloudDailyIpLimit> get copyWith => _$CoreError_CloudDailyIpLimitCopyWithImpl<CoreError_CloudDailyIpLimit>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_CloudDailyIpLimit&&(identical(other.resetsAt, resetsAt) || other.resetsAt == resetsAt));
}


@override
int get hashCode {
    return Object.hash(runtimeType,resetsAt);
}

@override
String toString() {
    return 'CoreError.cloudDailyIpLimit(resetsAt: $resetsAt)';
}


}

/// @nodoc
abstract mixin class $CoreError_CloudDailyIpLimitCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_CloudDailyIpLimitCopyWith(CoreError_CloudDailyIpLimit value, $Res Function(CoreError_CloudDailyIpLimit) _then) = _$CoreError_CloudDailyIpLimitCopyWithImpl;
@useResult
$Res call({
 int? resetsAt
});




}
/// @nodoc
class _$CoreError_CloudDailyIpLimitCopyWithImpl<$Res>
    implements $CoreError_CloudDailyIpLimitCopyWith<$Res> {
  _$CoreError_CloudDailyIpLimitCopyWithImpl(this._self, this._then);

  final CoreError_CloudDailyIpLimit _self;
  final $Res Function(CoreError_CloudDailyIpLimit) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? resetsAt = freezed,}) {
  return _then(CoreError_CloudDailyIpLimit(
resetsAt: freezed == resetsAt ? _self.resetsAt : resetsAt // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class CoreError_CloudContentBlocked extends CoreError {
  const CoreError_CloudContentBlocked(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_CloudContentBlocked);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.cloudContentBlocked()';
}


}




/// @nodoc


class CoreError_FileAlreadyExists extends CoreError {
  const CoreError_FileAlreadyExists(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_FileAlreadyExists);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.fileAlreadyExists()';
}


}




/// @nodoc


class CoreError_FileNotFound extends CoreError {
  const CoreError_FileNotFound(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_FileNotFound);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.fileNotFound()';
}


}




/// @nodoc


class CoreError_FilePermissionDenied extends CoreError {
  const CoreError_FilePermissionDenied(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_FilePermissionDenied);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.filePermissionDenied()';
}


}




/// @nodoc


class CoreError_FileQuotaExceeded extends CoreError {
  const CoreError_FileQuotaExceeded(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_FileQuotaExceeded);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.fileQuotaExceeded()';
}


}




/// @nodoc


class CoreError_FileInvalidPath extends CoreError {
  const CoreError_FileInvalidPath(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_FileInvalidPath);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.fileInvalidPath()';
}


}




/// @nodoc


class CoreError_ScreenShareUnsupported extends CoreError {
  const CoreError_ScreenShareUnsupported(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_ScreenShareUnsupported);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.screenShareUnsupported()';
}


}




/// @nodoc


class CoreError_OperationUnsupported extends CoreError {
  const CoreError_OperationUnsupported(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_OperationUnsupported);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.operationUnsupported()';
}


}




/// @nodoc


class CoreError_PermissionDenied extends CoreError {
  const CoreError_PermissionDenied(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_PermissionDenied);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.permissionDenied()';
}


}




/// @nodoc


class CoreError_MemberUnavailable extends CoreError {
  const CoreError_MemberUnavailable(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_MemberUnavailable);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.memberUnavailable()';
}


}




/// @nodoc


class CoreError_GroupUnavailable extends CoreError {
  const CoreError_GroupUnavailable(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_GroupUnavailable);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.groupUnavailable()';
}


}




/// @nodoc


class CoreError_OperationFailed extends CoreError {
  const CoreError_OperationFailed(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_OperationFailed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.operationFailed()';
}


}




/// @nodoc


class CoreError_TransferCancelled extends CoreError {
  const CoreError_TransferCancelled(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_TransferCancelled);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.transferCancelled()';
}


}




/// @nodoc


class CoreError_SoundCueTooLarge extends CoreError {
  const CoreError_SoundCueTooLarge({required this.maxBytes}): super._();
  

 final  int maxBytes;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_SoundCueTooLargeCopyWith<CoreError_SoundCueTooLarge> get copyWith => _$CoreError_SoundCueTooLargeCopyWithImpl<CoreError_SoundCueTooLarge>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_SoundCueTooLarge&&(identical(other.maxBytes, maxBytes) || other.maxBytes == maxBytes));
}


@override
int get hashCode {
    return Object.hash(runtimeType,maxBytes);
}

@override
String toString() {
    return 'CoreError.soundCueTooLarge(maxBytes: $maxBytes)';
}


}

/// @nodoc
abstract mixin class $CoreError_SoundCueTooLargeCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_SoundCueTooLargeCopyWith(CoreError_SoundCueTooLarge value, $Res Function(CoreError_SoundCueTooLarge) _then) = _$CoreError_SoundCueTooLargeCopyWithImpl;
@useResult
$Res call({
 int maxBytes
});




}
/// @nodoc
class _$CoreError_SoundCueTooLargeCopyWithImpl<$Res>
    implements $CoreError_SoundCueTooLargeCopyWith<$Res> {
  _$CoreError_SoundCueTooLargeCopyWithImpl(this._self, this._then);

  final CoreError_SoundCueTooLarge _self;
  final $Res Function(CoreError_SoundCueTooLarge) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? maxBytes = null,}) {
  return _then(CoreError_SoundCueTooLarge(
maxBytes: null == maxBytes ? _self.maxBytes : maxBytes // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreError_SoundCueTooLong extends CoreError {
  const CoreError_SoundCueTooLong({required this.maxSecs}): super._();
  

 final  int maxSecs;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_SoundCueTooLongCopyWith<CoreError_SoundCueTooLong> get copyWith => _$CoreError_SoundCueTooLongCopyWithImpl<CoreError_SoundCueTooLong>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_SoundCueTooLong&&(identical(other.maxSecs, maxSecs) || other.maxSecs == maxSecs));
}


@override
int get hashCode {
    return Object.hash(runtimeType,maxSecs);
}

@override
String toString() {
    return 'CoreError.soundCueTooLong(maxSecs: $maxSecs)';
}


}

/// @nodoc
abstract mixin class $CoreError_SoundCueTooLongCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_SoundCueTooLongCopyWith(CoreError_SoundCueTooLong value, $Res Function(CoreError_SoundCueTooLong) _then) = _$CoreError_SoundCueTooLongCopyWithImpl;
@useResult
$Res call({
 int maxSecs
});




}
/// @nodoc
class _$CoreError_SoundCueTooLongCopyWithImpl<$Res>
    implements $CoreError_SoundCueTooLongCopyWith<$Res> {
  _$CoreError_SoundCueTooLongCopyWithImpl(this._self, this._then);

  final CoreError_SoundCueTooLong _self;
  final $Res Function(CoreError_SoundCueTooLong) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? maxSecs = null,}) {
  return _then(CoreError_SoundCueTooLong(
maxSecs: null == maxSecs ? _self.maxSecs : maxSecs // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreError_SoundCueUnsupportedFormat extends CoreError {
  const CoreError_SoundCueUnsupportedFormat(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_SoundCueUnsupportedFormat);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreError.soundCueUnsupportedFormat()';
}


}




/// @nodoc


class CoreError_Internal extends CoreError {
  const CoreError_Internal({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreError_InternalCopyWith<CoreError_Internal> get copyWith => _$CoreError_InternalCopyWithImpl<CoreError_Internal>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreError_Internal&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreError.internal(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreError_InternalCopyWith<$Res> implements $CoreErrorCopyWith<$Res> {
  factory $CoreError_InternalCopyWith(CoreError_Internal value, $Res Function(CoreError_Internal) _then) = _$CoreError_InternalCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreError_InternalCopyWithImpl<$Res>
    implements $CoreError_InternalCopyWith<$Res> {
  _$CoreError_InternalCopyWithImpl(this._self, this._then);

  final CoreError_Internal _self;
  final $Res Function(CoreError_Internal) _then;

/// Create a copy of CoreError
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreError_Internal(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$CoreEvent {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreEvent()';
}


}

/// @nodoc
class $CoreEventCopyWith<$Res>  {
$CoreEventCopyWith(CoreEvent _, $Res Function(CoreEvent) __);
}


/// Adds pattern-matching-related methods to [CoreEvent].
extension CoreEventPatterns on CoreEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( CoreEvent_Network value)?  network,TResult Function( CoreEvent_AccessChanged value)?  accessChanged,TResult Function( CoreEvent_State value)?  state,TResult Function( CoreEvent_Servers value)?  servers,TResult Function( CoreEvent_Identities value)?  identities,TResult Function( CoreEvent_SecretsStoreState value)?  secretsStoreState,TResult Function( CoreEvent_ConnectPasswordRequired value)?  connectPasswordRequired,TResult Function( CoreEvent_ServerIconUpdated value)?  serverIconUpdated,TResult Function( CoreEvent_AvatarUpdated value)?  avatarUpdated,TResult Function( CoreEvent_Snapshot value)?  snapshot,TResult Function( CoreEvent_Channels value)?  channels,TResult Function( CoreEvent_ChannelDescriptionsInvalidated value)?  channelDescriptionsInvalidated,TResult Function( CoreEvent_Typing value)?  typing,TResult Function( CoreEvent_History value)?  history,TResult Function( CoreEvent_TextMessage value)?  textMessage,TResult Function( CoreEvent_Poked value)?  poked,TResult Function( CoreEvent_ClientJoined value)?  clientJoined,TResult Function( CoreEvent_ClientLeft value)?  clientLeft,TResult Function( CoreEvent_ClientMoved value)?  clientMoved,TResult Function( CoreEvent_ClientUpdated value)?  clientUpdated,TResult Function( CoreEvent_Kicked value)?  kicked,TResult Function( CoreEvent_Voice value)?  voice,TResult Function( CoreEvent_MemberAudioChanged value)?  memberAudioChanged,TResult Function( CoreEvent_SoundCuesChanged value)?  soundCuesChanged,TResult Function( CoreEvent_AudioDevicesReset value)?  audioDevicesReset,TResult Function( CoreEvent_AudioDevicesChanged value)?  audioDevicesChanged,TResult Function( CoreEvent_Speaking value)?  speaking,TResult Function( CoreEvent_SelfSpeaking value)?  selfSpeaking,TResult Function( CoreEvent_Levels value)?  levels,TResult Function( CoreEvent_IdentityUpgrade value)?  identityUpgrade,TResult Function( CoreEvent_IdentityUpgraded value)?  identityUpgraded,TResult Function( CoreEvent_TransferStarted value)?  transferStarted,TResult Function( CoreEvent_TransferProgress value)?  transferProgress,TResult Function( CoreEvent_TransferFinished value)?  transferFinished,TResult Function( CoreEvent_Streams value)?  streams,TResult Function( CoreEvent_StreamOffer value)?  streamOffer,TResult Function( CoreEvent_StreamIceCandidate value)?  streamIceCandidate,TResult Function( CoreEvent_StreamEnded value)?  streamEnded,TResult Function( CoreEvent_ScreenSharePublished value)?  screenSharePublished,TResult Function( CoreEvent_ScreenShareStopped value)?  screenShareStopped,TResult Function( CoreEvent_StreamViewerJoinRequested value)?  streamViewerJoinRequested,TResult Function( CoreEvent_PublisherSignalReceived value)?  publisherSignalReceived,TResult Function( CoreEvent_StreamViewerLeft value)?  streamViewerLeft,TResult Function( CoreEvent_Log value)?  log,TResult Function( CoreEvent_Denied value)?  denied,TResult Function( CoreEvent_Failed value)?  failed,required TResult orElse(),}){
final _that = this;
switch (_that) {
case CoreEvent_Network() when network != null:
return network(_that);case CoreEvent_AccessChanged() when accessChanged != null:
return accessChanged(_that);case CoreEvent_State() when state != null:
return state(_that);case CoreEvent_Servers() when servers != null:
return servers(_that);case CoreEvent_Identities() when identities != null:
return identities(_that);case CoreEvent_SecretsStoreState() when secretsStoreState != null:
return secretsStoreState(_that);case CoreEvent_ConnectPasswordRequired() when connectPasswordRequired != null:
return connectPasswordRequired(_that);case CoreEvent_ServerIconUpdated() when serverIconUpdated != null:
return serverIconUpdated(_that);case CoreEvent_AvatarUpdated() when avatarUpdated != null:
return avatarUpdated(_that);case CoreEvent_Snapshot() when snapshot != null:
return snapshot(_that);case CoreEvent_Channels() when channels != null:
return channels(_that);case CoreEvent_ChannelDescriptionsInvalidated() when channelDescriptionsInvalidated != null:
return channelDescriptionsInvalidated(_that);case CoreEvent_Typing() when typing != null:
return typing(_that);case CoreEvent_History() when history != null:
return history(_that);case CoreEvent_TextMessage() when textMessage != null:
return textMessage(_that);case CoreEvent_Poked() when poked != null:
return poked(_that);case CoreEvent_ClientJoined() when clientJoined != null:
return clientJoined(_that);case CoreEvent_ClientLeft() when clientLeft != null:
return clientLeft(_that);case CoreEvent_ClientMoved() when clientMoved != null:
return clientMoved(_that);case CoreEvent_ClientUpdated() when clientUpdated != null:
return clientUpdated(_that);case CoreEvent_Kicked() when kicked != null:
return kicked(_that);case CoreEvent_Voice() when voice != null:
return voice(_that);case CoreEvent_MemberAudioChanged() when memberAudioChanged != null:
return memberAudioChanged(_that);case CoreEvent_SoundCuesChanged() when soundCuesChanged != null:
return soundCuesChanged(_that);case CoreEvent_AudioDevicesReset() when audioDevicesReset != null:
return audioDevicesReset(_that);case CoreEvent_AudioDevicesChanged() when audioDevicesChanged != null:
return audioDevicesChanged(_that);case CoreEvent_Speaking() when speaking != null:
return speaking(_that);case CoreEvent_SelfSpeaking() when selfSpeaking != null:
return selfSpeaking(_that);case CoreEvent_Levels() when levels != null:
return levels(_that);case CoreEvent_IdentityUpgrade() when identityUpgrade != null:
return identityUpgrade(_that);case CoreEvent_IdentityUpgraded() when identityUpgraded != null:
return identityUpgraded(_that);case CoreEvent_TransferStarted() when transferStarted != null:
return transferStarted(_that);case CoreEvent_TransferProgress() when transferProgress != null:
return transferProgress(_that);case CoreEvent_TransferFinished() when transferFinished != null:
return transferFinished(_that);case CoreEvent_Streams() when streams != null:
return streams(_that);case CoreEvent_StreamOffer() when streamOffer != null:
return streamOffer(_that);case CoreEvent_StreamIceCandidate() when streamIceCandidate != null:
return streamIceCandidate(_that);case CoreEvent_StreamEnded() when streamEnded != null:
return streamEnded(_that);case CoreEvent_ScreenSharePublished() when screenSharePublished != null:
return screenSharePublished(_that);case CoreEvent_ScreenShareStopped() when screenShareStopped != null:
return screenShareStopped(_that);case CoreEvent_StreamViewerJoinRequested() when streamViewerJoinRequested != null:
return streamViewerJoinRequested(_that);case CoreEvent_PublisherSignalReceived() when publisherSignalReceived != null:
return publisherSignalReceived(_that);case CoreEvent_StreamViewerLeft() when streamViewerLeft != null:
return streamViewerLeft(_that);case CoreEvent_Log() when log != null:
return log(_that);case CoreEvent_Denied() when denied != null:
return denied(_that);case CoreEvent_Failed() when failed != null:
return failed(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( CoreEvent_Network value)  network,required TResult Function( CoreEvent_AccessChanged value)  accessChanged,required TResult Function( CoreEvent_State value)  state,required TResult Function( CoreEvent_Servers value)  servers,required TResult Function( CoreEvent_Identities value)  identities,required TResult Function( CoreEvent_SecretsStoreState value)  secretsStoreState,required TResult Function( CoreEvent_ConnectPasswordRequired value)  connectPasswordRequired,required TResult Function( CoreEvent_ServerIconUpdated value)  serverIconUpdated,required TResult Function( CoreEvent_AvatarUpdated value)  avatarUpdated,required TResult Function( CoreEvent_Snapshot value)  snapshot,required TResult Function( CoreEvent_Channels value)  channels,required TResult Function( CoreEvent_ChannelDescriptionsInvalidated value)  channelDescriptionsInvalidated,required TResult Function( CoreEvent_Typing value)  typing,required TResult Function( CoreEvent_History value)  history,required TResult Function( CoreEvent_TextMessage value)  textMessage,required TResult Function( CoreEvent_Poked value)  poked,required TResult Function( CoreEvent_ClientJoined value)  clientJoined,required TResult Function( CoreEvent_ClientLeft value)  clientLeft,required TResult Function( CoreEvent_ClientMoved value)  clientMoved,required TResult Function( CoreEvent_ClientUpdated value)  clientUpdated,required TResult Function( CoreEvent_Kicked value)  kicked,required TResult Function( CoreEvent_Voice value)  voice,required TResult Function( CoreEvent_MemberAudioChanged value)  memberAudioChanged,required TResult Function( CoreEvent_SoundCuesChanged value)  soundCuesChanged,required TResult Function( CoreEvent_AudioDevicesReset value)  audioDevicesReset,required TResult Function( CoreEvent_AudioDevicesChanged value)  audioDevicesChanged,required TResult Function( CoreEvent_Speaking value)  speaking,required TResult Function( CoreEvent_SelfSpeaking value)  selfSpeaking,required TResult Function( CoreEvent_Levels value)  levels,required TResult Function( CoreEvent_IdentityUpgrade value)  identityUpgrade,required TResult Function( CoreEvent_IdentityUpgraded value)  identityUpgraded,required TResult Function( CoreEvent_TransferStarted value)  transferStarted,required TResult Function( CoreEvent_TransferProgress value)  transferProgress,required TResult Function( CoreEvent_TransferFinished value)  transferFinished,required TResult Function( CoreEvent_Streams value)  streams,required TResult Function( CoreEvent_StreamOffer value)  streamOffer,required TResult Function( CoreEvent_StreamIceCandidate value)  streamIceCandidate,required TResult Function( CoreEvent_StreamEnded value)  streamEnded,required TResult Function( CoreEvent_ScreenSharePublished value)  screenSharePublished,required TResult Function( CoreEvent_ScreenShareStopped value)  screenShareStopped,required TResult Function( CoreEvent_StreamViewerJoinRequested value)  streamViewerJoinRequested,required TResult Function( CoreEvent_PublisherSignalReceived value)  publisherSignalReceived,required TResult Function( CoreEvent_StreamViewerLeft value)  streamViewerLeft,required TResult Function( CoreEvent_Log value)  log,required TResult Function( CoreEvent_Denied value)  denied,required TResult Function( CoreEvent_Failed value)  failed,}){
final _that = this;
switch (_that) {
case CoreEvent_Network():
return network(_that);case CoreEvent_AccessChanged():
return accessChanged(_that);case CoreEvent_State():
return state(_that);case CoreEvent_Servers():
return servers(_that);case CoreEvent_Identities():
return identities(_that);case CoreEvent_SecretsStoreState():
return secretsStoreState(_that);case CoreEvent_ConnectPasswordRequired():
return connectPasswordRequired(_that);case CoreEvent_ServerIconUpdated():
return serverIconUpdated(_that);case CoreEvent_AvatarUpdated():
return avatarUpdated(_that);case CoreEvent_Snapshot():
return snapshot(_that);case CoreEvent_Channels():
return channels(_that);case CoreEvent_ChannelDescriptionsInvalidated():
return channelDescriptionsInvalidated(_that);case CoreEvent_Typing():
return typing(_that);case CoreEvent_History():
return history(_that);case CoreEvent_TextMessage():
return textMessage(_that);case CoreEvent_Poked():
return poked(_that);case CoreEvent_ClientJoined():
return clientJoined(_that);case CoreEvent_ClientLeft():
return clientLeft(_that);case CoreEvent_ClientMoved():
return clientMoved(_that);case CoreEvent_ClientUpdated():
return clientUpdated(_that);case CoreEvent_Kicked():
return kicked(_that);case CoreEvent_Voice():
return voice(_that);case CoreEvent_MemberAudioChanged():
return memberAudioChanged(_that);case CoreEvent_SoundCuesChanged():
return soundCuesChanged(_that);case CoreEvent_AudioDevicesReset():
return audioDevicesReset(_that);case CoreEvent_AudioDevicesChanged():
return audioDevicesChanged(_that);case CoreEvent_Speaking():
return speaking(_that);case CoreEvent_SelfSpeaking():
return selfSpeaking(_that);case CoreEvent_Levels():
return levels(_that);case CoreEvent_IdentityUpgrade():
return identityUpgrade(_that);case CoreEvent_IdentityUpgraded():
return identityUpgraded(_that);case CoreEvent_TransferStarted():
return transferStarted(_that);case CoreEvent_TransferProgress():
return transferProgress(_that);case CoreEvent_TransferFinished():
return transferFinished(_that);case CoreEvent_Streams():
return streams(_that);case CoreEvent_StreamOffer():
return streamOffer(_that);case CoreEvent_StreamIceCandidate():
return streamIceCandidate(_that);case CoreEvent_StreamEnded():
return streamEnded(_that);case CoreEvent_ScreenSharePublished():
return screenSharePublished(_that);case CoreEvent_ScreenShareStopped():
return screenShareStopped(_that);case CoreEvent_StreamViewerJoinRequested():
return streamViewerJoinRequested(_that);case CoreEvent_PublisherSignalReceived():
return publisherSignalReceived(_that);case CoreEvent_StreamViewerLeft():
return streamViewerLeft(_that);case CoreEvent_Log():
return log(_that);case CoreEvent_Denied():
return denied(_that);case CoreEvent_Failed():
return failed(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( CoreEvent_Network value)?  network,TResult? Function( CoreEvent_AccessChanged value)?  accessChanged,TResult? Function( CoreEvent_State value)?  state,TResult? Function( CoreEvent_Servers value)?  servers,TResult? Function( CoreEvent_Identities value)?  identities,TResult? Function( CoreEvent_SecretsStoreState value)?  secretsStoreState,TResult? Function( CoreEvent_ConnectPasswordRequired value)?  connectPasswordRequired,TResult? Function( CoreEvent_ServerIconUpdated value)?  serverIconUpdated,TResult? Function( CoreEvent_AvatarUpdated value)?  avatarUpdated,TResult? Function( CoreEvent_Snapshot value)?  snapshot,TResult? Function( CoreEvent_Channels value)?  channels,TResult? Function( CoreEvent_ChannelDescriptionsInvalidated value)?  channelDescriptionsInvalidated,TResult? Function( CoreEvent_Typing value)?  typing,TResult? Function( CoreEvent_History value)?  history,TResult? Function( CoreEvent_TextMessage value)?  textMessage,TResult? Function( CoreEvent_Poked value)?  poked,TResult? Function( CoreEvent_ClientJoined value)?  clientJoined,TResult? Function( CoreEvent_ClientLeft value)?  clientLeft,TResult? Function( CoreEvent_ClientMoved value)?  clientMoved,TResult? Function( CoreEvent_ClientUpdated value)?  clientUpdated,TResult? Function( CoreEvent_Kicked value)?  kicked,TResult? Function( CoreEvent_Voice value)?  voice,TResult? Function( CoreEvent_MemberAudioChanged value)?  memberAudioChanged,TResult? Function( CoreEvent_SoundCuesChanged value)?  soundCuesChanged,TResult? Function( CoreEvent_AudioDevicesReset value)?  audioDevicesReset,TResult? Function( CoreEvent_AudioDevicesChanged value)?  audioDevicesChanged,TResult? Function( CoreEvent_Speaking value)?  speaking,TResult? Function( CoreEvent_SelfSpeaking value)?  selfSpeaking,TResult? Function( CoreEvent_Levels value)?  levels,TResult? Function( CoreEvent_IdentityUpgrade value)?  identityUpgrade,TResult? Function( CoreEvent_IdentityUpgraded value)?  identityUpgraded,TResult? Function( CoreEvent_TransferStarted value)?  transferStarted,TResult? Function( CoreEvent_TransferProgress value)?  transferProgress,TResult? Function( CoreEvent_TransferFinished value)?  transferFinished,TResult? Function( CoreEvent_Streams value)?  streams,TResult? Function( CoreEvent_StreamOffer value)?  streamOffer,TResult? Function( CoreEvent_StreamIceCandidate value)?  streamIceCandidate,TResult? Function( CoreEvent_StreamEnded value)?  streamEnded,TResult? Function( CoreEvent_ScreenSharePublished value)?  screenSharePublished,TResult? Function( CoreEvent_ScreenShareStopped value)?  screenShareStopped,TResult? Function( CoreEvent_StreamViewerJoinRequested value)?  streamViewerJoinRequested,TResult? Function( CoreEvent_PublisherSignalReceived value)?  publisherSignalReceived,TResult? Function( CoreEvent_StreamViewerLeft value)?  streamViewerLeft,TResult? Function( CoreEvent_Log value)?  log,TResult? Function( CoreEvent_Denied value)?  denied,TResult? Function( CoreEvent_Failed value)?  failed,}){
final _that = this;
switch (_that) {
case CoreEvent_Network() when network != null:
return network(_that);case CoreEvent_AccessChanged() when accessChanged != null:
return accessChanged(_that);case CoreEvent_State() when state != null:
return state(_that);case CoreEvent_Servers() when servers != null:
return servers(_that);case CoreEvent_Identities() when identities != null:
return identities(_that);case CoreEvent_SecretsStoreState() when secretsStoreState != null:
return secretsStoreState(_that);case CoreEvent_ConnectPasswordRequired() when connectPasswordRequired != null:
return connectPasswordRequired(_that);case CoreEvent_ServerIconUpdated() when serverIconUpdated != null:
return serverIconUpdated(_that);case CoreEvent_AvatarUpdated() when avatarUpdated != null:
return avatarUpdated(_that);case CoreEvent_Snapshot() when snapshot != null:
return snapshot(_that);case CoreEvent_Channels() when channels != null:
return channels(_that);case CoreEvent_ChannelDescriptionsInvalidated() when channelDescriptionsInvalidated != null:
return channelDescriptionsInvalidated(_that);case CoreEvent_Typing() when typing != null:
return typing(_that);case CoreEvent_History() when history != null:
return history(_that);case CoreEvent_TextMessage() when textMessage != null:
return textMessage(_that);case CoreEvent_Poked() when poked != null:
return poked(_that);case CoreEvent_ClientJoined() when clientJoined != null:
return clientJoined(_that);case CoreEvent_ClientLeft() when clientLeft != null:
return clientLeft(_that);case CoreEvent_ClientMoved() when clientMoved != null:
return clientMoved(_that);case CoreEvent_ClientUpdated() when clientUpdated != null:
return clientUpdated(_that);case CoreEvent_Kicked() when kicked != null:
return kicked(_that);case CoreEvent_Voice() when voice != null:
return voice(_that);case CoreEvent_MemberAudioChanged() when memberAudioChanged != null:
return memberAudioChanged(_that);case CoreEvent_SoundCuesChanged() when soundCuesChanged != null:
return soundCuesChanged(_that);case CoreEvent_AudioDevicesReset() when audioDevicesReset != null:
return audioDevicesReset(_that);case CoreEvent_AudioDevicesChanged() when audioDevicesChanged != null:
return audioDevicesChanged(_that);case CoreEvent_Speaking() when speaking != null:
return speaking(_that);case CoreEvent_SelfSpeaking() when selfSpeaking != null:
return selfSpeaking(_that);case CoreEvent_Levels() when levels != null:
return levels(_that);case CoreEvent_IdentityUpgrade() when identityUpgrade != null:
return identityUpgrade(_that);case CoreEvent_IdentityUpgraded() when identityUpgraded != null:
return identityUpgraded(_that);case CoreEvent_TransferStarted() when transferStarted != null:
return transferStarted(_that);case CoreEvent_TransferProgress() when transferProgress != null:
return transferProgress(_that);case CoreEvent_TransferFinished() when transferFinished != null:
return transferFinished(_that);case CoreEvent_Streams() when streams != null:
return streams(_that);case CoreEvent_StreamOffer() when streamOffer != null:
return streamOffer(_that);case CoreEvent_StreamIceCandidate() when streamIceCandidate != null:
return streamIceCandidate(_that);case CoreEvent_StreamEnded() when streamEnded != null:
return streamEnded(_that);case CoreEvent_ScreenSharePublished() when screenSharePublished != null:
return screenSharePublished(_that);case CoreEvent_ScreenShareStopped() when screenShareStopped != null:
return screenShareStopped(_that);case CoreEvent_StreamViewerJoinRequested() when streamViewerJoinRequested != null:
return streamViewerJoinRequested(_that);case CoreEvent_PublisherSignalReceived() when publisherSignalReceived != null:
return publisherSignalReceived(_that);case CoreEvent_StreamViewerLeft() when streamViewerLeft != null:
return streamViewerLeft(_that);case CoreEvent_Log() when log != null:
return log(_that);case CoreEvent_Denied() when denied != null:
return denied(_that);case CoreEvent_Failed() when failed != null:
return failed(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( NetworkTelemetry telemetry)?  network,TResult Function()?  accessChanged,TResult Function( CoreSessionState state,  String? connectedIdentityId)?  state,TResult Function( List<ServerProfileView> profiles)?  servers,TResult Function( IdentityListView list)?  identities,TResult Function( bool locked)?  secretsStoreState,TResult Function( String serverId,  ConnectPasswordKindView kind)?  connectPasswordRequired,TResult Function( String serverId,  Uint8List? bytes)?  serverIconUpdated,TResult Function( String uid)?  avatarUpdated,TResult Function( List<ChannelView> channels,  List<ClientView> clients)?  snapshot,TResult Function( List<ChannelView> channels)?  channels,TResult Function( List<int> channelIds)?  channelDescriptionsInvalidated,TResult Function( List<TypingPeerView> peers)?  typing,TResult Function( List<CoreMessage> messages,  bool hasMore,  int? oldestCursor)?  history,TResult Function( int seq,  int historyCursor,  String from,  String fromUid,  int fromId,  String message,  int targetMode,  int targetId,  String peerUid,  bool fromSelf,  int at)?  textMessage,TResult Function( String from,  String message)?  poked,TResult Function( ClientView client)?  clientJoined,TResult Function( int id)?  clientLeft,TResult Function( ClientView client)?  clientMoved,TResult Function( ClientView client)?  clientUpdated,TResult Function( CoreKickKind kind,  String invokerName,  String reason,  int? banDurationMs)?  kicked,TResult Function( CoreVoiceState state)?  voice,TResult Function( List<CoreMemberAudioOverride> overrides)?  memberAudioChanged,TResult Function( CoreSoundCuesSettings settings)?  soundCuesChanged,TResult Function( bool input,  bool output)?  audioDevicesReset,TResult Function()?  audioDevicesChanged,TResult Function( Int32List clientIds)?  speaking,TResult Function( bool speaking)?  selfSpeaking,TResult Function( double mic,  double received)?  levels,TResult Function( String identityId,  int from,  int to)?  identityUpgrade,TResult Function( String identityId,  int level)?  identityUpgraded,TResult Function( int id,  CoreTransferDirection direction,  String remotePath,  int total)?  transferStarted,TResult Function( int id,  int transferred,  int total)?  transferProgress,TResult Function( int id,  String? error,  bool cancelled)?  transferFinished,TResult Function( List<StreamView> streams,  String? watching)?  streams,TResult Function( String streamId,  int sourceClientId,  String sdp)?  streamOffer,TResult Function( String streamId,  int sourceClientId,  String sdp,  String? mid,  int? mLine)?  streamIceCandidate,TResult Function( String streamId,  StreamEndReason reason)?  streamEnded,TResult Function( String streamId)?  screenSharePublished,TResult Function()?  screenShareStopped,TResult Function( String streamId,  int viewerClid)?  streamViewerJoinRequested,TResult Function( String streamId,  int viewerClid,  PublisherSignal signal)?  publisherSignalReceived,TResult Function( String streamId,  int viewerClid)?  streamViewerLeft,TResult Function( String level,  String message)?  log,TResult Function( String message)?  denied,TResult Function( String message)?  failed,required TResult orElse(),}) {final _that = this;
switch (_that) {
case CoreEvent_Network() when network != null:
return network(_that.telemetry);case CoreEvent_AccessChanged() when accessChanged != null:
return accessChanged();case CoreEvent_State() when state != null:
return state(_that.state,_that.connectedIdentityId);case CoreEvent_Servers() when servers != null:
return servers(_that.profiles);case CoreEvent_Identities() when identities != null:
return identities(_that.list);case CoreEvent_SecretsStoreState() when secretsStoreState != null:
return secretsStoreState(_that.locked);case CoreEvent_ConnectPasswordRequired() when connectPasswordRequired != null:
return connectPasswordRequired(_that.serverId,_that.kind);case CoreEvent_ServerIconUpdated() when serverIconUpdated != null:
return serverIconUpdated(_that.serverId,_that.bytes);case CoreEvent_AvatarUpdated() when avatarUpdated != null:
return avatarUpdated(_that.uid);case CoreEvent_Snapshot() when snapshot != null:
return snapshot(_that.channels,_that.clients);case CoreEvent_Channels() when channels != null:
return channels(_that.channels);case CoreEvent_ChannelDescriptionsInvalidated() when channelDescriptionsInvalidated != null:
return channelDescriptionsInvalidated(_that.channelIds);case CoreEvent_Typing() when typing != null:
return typing(_that.peers);case CoreEvent_History() when history != null:
return history(_that.messages,_that.hasMore,_that.oldestCursor);case CoreEvent_TextMessage() when textMessage != null:
return textMessage(_that.seq,_that.historyCursor,_that.from,_that.fromUid,_that.fromId,_that.message,_that.targetMode,_that.targetId,_that.peerUid,_that.fromSelf,_that.at);case CoreEvent_Poked() when poked != null:
return poked(_that.from,_that.message);case CoreEvent_ClientJoined() when clientJoined != null:
return clientJoined(_that.client);case CoreEvent_ClientLeft() when clientLeft != null:
return clientLeft(_that.id);case CoreEvent_ClientMoved() when clientMoved != null:
return clientMoved(_that.client);case CoreEvent_ClientUpdated() when clientUpdated != null:
return clientUpdated(_that.client);case CoreEvent_Kicked() when kicked != null:
return kicked(_that.kind,_that.invokerName,_that.reason,_that.banDurationMs);case CoreEvent_Voice() when voice != null:
return voice(_that.state);case CoreEvent_MemberAudioChanged() when memberAudioChanged != null:
return memberAudioChanged(_that.overrides);case CoreEvent_SoundCuesChanged() when soundCuesChanged != null:
return soundCuesChanged(_that.settings);case CoreEvent_AudioDevicesReset() when audioDevicesReset != null:
return audioDevicesReset(_that.input,_that.output);case CoreEvent_AudioDevicesChanged() when audioDevicesChanged != null:
return audioDevicesChanged();case CoreEvent_Speaking() when speaking != null:
return speaking(_that.clientIds);case CoreEvent_SelfSpeaking() when selfSpeaking != null:
return selfSpeaking(_that.speaking);case CoreEvent_Levels() when levels != null:
return levels(_that.mic,_that.received);case CoreEvent_IdentityUpgrade() when identityUpgrade != null:
return identityUpgrade(_that.identityId,_that.from,_that.to);case CoreEvent_IdentityUpgraded() when identityUpgraded != null:
return identityUpgraded(_that.identityId,_that.level);case CoreEvent_TransferStarted() when transferStarted != null:
return transferStarted(_that.id,_that.direction,_that.remotePath,_that.total);case CoreEvent_TransferProgress() when transferProgress != null:
return transferProgress(_that.id,_that.transferred,_that.total);case CoreEvent_TransferFinished() when transferFinished != null:
return transferFinished(_that.id,_that.error,_that.cancelled);case CoreEvent_Streams() when streams != null:
return streams(_that.streams,_that.watching);case CoreEvent_StreamOffer() when streamOffer != null:
return streamOffer(_that.streamId,_that.sourceClientId,_that.sdp);case CoreEvent_StreamIceCandidate() when streamIceCandidate != null:
return streamIceCandidate(_that.streamId,_that.sourceClientId,_that.sdp,_that.mid,_that.mLine);case CoreEvent_StreamEnded() when streamEnded != null:
return streamEnded(_that.streamId,_that.reason);case CoreEvent_ScreenSharePublished() when screenSharePublished != null:
return screenSharePublished(_that.streamId);case CoreEvent_ScreenShareStopped() when screenShareStopped != null:
return screenShareStopped();case CoreEvent_StreamViewerJoinRequested() when streamViewerJoinRequested != null:
return streamViewerJoinRequested(_that.streamId,_that.viewerClid);case CoreEvent_PublisherSignalReceived() when publisherSignalReceived != null:
return publisherSignalReceived(_that.streamId,_that.viewerClid,_that.signal);case CoreEvent_StreamViewerLeft() when streamViewerLeft != null:
return streamViewerLeft(_that.streamId,_that.viewerClid);case CoreEvent_Log() when log != null:
return log(_that.level,_that.message);case CoreEvent_Denied() when denied != null:
return denied(_that.message);case CoreEvent_Failed() when failed != null:
return failed(_that.message);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( NetworkTelemetry telemetry)  network,required TResult Function()  accessChanged,required TResult Function( CoreSessionState state,  String? connectedIdentityId)  state,required TResult Function( List<ServerProfileView> profiles)  servers,required TResult Function( IdentityListView list)  identities,required TResult Function( bool locked)  secretsStoreState,required TResult Function( String serverId,  ConnectPasswordKindView kind)  connectPasswordRequired,required TResult Function( String serverId,  Uint8List? bytes)  serverIconUpdated,required TResult Function( String uid)  avatarUpdated,required TResult Function( List<ChannelView> channels,  List<ClientView> clients)  snapshot,required TResult Function( List<ChannelView> channels)  channels,required TResult Function( List<int> channelIds)  channelDescriptionsInvalidated,required TResult Function( List<TypingPeerView> peers)  typing,required TResult Function( List<CoreMessage> messages,  bool hasMore,  int? oldestCursor)  history,required TResult Function( int seq,  int historyCursor,  String from,  String fromUid,  int fromId,  String message,  int targetMode,  int targetId,  String peerUid,  bool fromSelf,  int at)  textMessage,required TResult Function( String from,  String message)  poked,required TResult Function( ClientView client)  clientJoined,required TResult Function( int id)  clientLeft,required TResult Function( ClientView client)  clientMoved,required TResult Function( ClientView client)  clientUpdated,required TResult Function( CoreKickKind kind,  String invokerName,  String reason,  int? banDurationMs)  kicked,required TResult Function( CoreVoiceState state)  voice,required TResult Function( List<CoreMemberAudioOverride> overrides)  memberAudioChanged,required TResult Function( CoreSoundCuesSettings settings)  soundCuesChanged,required TResult Function( bool input,  bool output)  audioDevicesReset,required TResult Function()  audioDevicesChanged,required TResult Function( Int32List clientIds)  speaking,required TResult Function( bool speaking)  selfSpeaking,required TResult Function( double mic,  double received)  levels,required TResult Function( String identityId,  int from,  int to)  identityUpgrade,required TResult Function( String identityId,  int level)  identityUpgraded,required TResult Function( int id,  CoreTransferDirection direction,  String remotePath,  int total)  transferStarted,required TResult Function( int id,  int transferred,  int total)  transferProgress,required TResult Function( int id,  String? error,  bool cancelled)  transferFinished,required TResult Function( List<StreamView> streams,  String? watching)  streams,required TResult Function( String streamId,  int sourceClientId,  String sdp)  streamOffer,required TResult Function( String streamId,  int sourceClientId,  String sdp,  String? mid,  int? mLine)  streamIceCandidate,required TResult Function( String streamId,  StreamEndReason reason)  streamEnded,required TResult Function( String streamId)  screenSharePublished,required TResult Function()  screenShareStopped,required TResult Function( String streamId,  int viewerClid)  streamViewerJoinRequested,required TResult Function( String streamId,  int viewerClid,  PublisherSignal signal)  publisherSignalReceived,required TResult Function( String streamId,  int viewerClid)  streamViewerLeft,required TResult Function( String level,  String message)  log,required TResult Function( String message)  denied,required TResult Function( String message)  failed,}) {final _that = this;
switch (_that) {
case CoreEvent_Network():
return network(_that.telemetry);case CoreEvent_AccessChanged():
return accessChanged();case CoreEvent_State():
return state(_that.state,_that.connectedIdentityId);case CoreEvent_Servers():
return servers(_that.profiles);case CoreEvent_Identities():
return identities(_that.list);case CoreEvent_SecretsStoreState():
return secretsStoreState(_that.locked);case CoreEvent_ConnectPasswordRequired():
return connectPasswordRequired(_that.serverId,_that.kind);case CoreEvent_ServerIconUpdated():
return serverIconUpdated(_that.serverId,_that.bytes);case CoreEvent_AvatarUpdated():
return avatarUpdated(_that.uid);case CoreEvent_Snapshot():
return snapshot(_that.channels,_that.clients);case CoreEvent_Channels():
return channels(_that.channels);case CoreEvent_ChannelDescriptionsInvalidated():
return channelDescriptionsInvalidated(_that.channelIds);case CoreEvent_Typing():
return typing(_that.peers);case CoreEvent_History():
return history(_that.messages,_that.hasMore,_that.oldestCursor);case CoreEvent_TextMessage():
return textMessage(_that.seq,_that.historyCursor,_that.from,_that.fromUid,_that.fromId,_that.message,_that.targetMode,_that.targetId,_that.peerUid,_that.fromSelf,_that.at);case CoreEvent_Poked():
return poked(_that.from,_that.message);case CoreEvent_ClientJoined():
return clientJoined(_that.client);case CoreEvent_ClientLeft():
return clientLeft(_that.id);case CoreEvent_ClientMoved():
return clientMoved(_that.client);case CoreEvent_ClientUpdated():
return clientUpdated(_that.client);case CoreEvent_Kicked():
return kicked(_that.kind,_that.invokerName,_that.reason,_that.banDurationMs);case CoreEvent_Voice():
return voice(_that.state);case CoreEvent_MemberAudioChanged():
return memberAudioChanged(_that.overrides);case CoreEvent_SoundCuesChanged():
return soundCuesChanged(_that.settings);case CoreEvent_AudioDevicesReset():
return audioDevicesReset(_that.input,_that.output);case CoreEvent_AudioDevicesChanged():
return audioDevicesChanged();case CoreEvent_Speaking():
return speaking(_that.clientIds);case CoreEvent_SelfSpeaking():
return selfSpeaking(_that.speaking);case CoreEvent_Levels():
return levels(_that.mic,_that.received);case CoreEvent_IdentityUpgrade():
return identityUpgrade(_that.identityId,_that.from,_that.to);case CoreEvent_IdentityUpgraded():
return identityUpgraded(_that.identityId,_that.level);case CoreEvent_TransferStarted():
return transferStarted(_that.id,_that.direction,_that.remotePath,_that.total);case CoreEvent_TransferProgress():
return transferProgress(_that.id,_that.transferred,_that.total);case CoreEvent_TransferFinished():
return transferFinished(_that.id,_that.error,_that.cancelled);case CoreEvent_Streams():
return streams(_that.streams,_that.watching);case CoreEvent_StreamOffer():
return streamOffer(_that.streamId,_that.sourceClientId,_that.sdp);case CoreEvent_StreamIceCandidate():
return streamIceCandidate(_that.streamId,_that.sourceClientId,_that.sdp,_that.mid,_that.mLine);case CoreEvent_StreamEnded():
return streamEnded(_that.streamId,_that.reason);case CoreEvent_ScreenSharePublished():
return screenSharePublished(_that.streamId);case CoreEvent_ScreenShareStopped():
return screenShareStopped();case CoreEvent_StreamViewerJoinRequested():
return streamViewerJoinRequested(_that.streamId,_that.viewerClid);case CoreEvent_PublisherSignalReceived():
return publisherSignalReceived(_that.streamId,_that.viewerClid,_that.signal);case CoreEvent_StreamViewerLeft():
return streamViewerLeft(_that.streamId,_that.viewerClid);case CoreEvent_Log():
return log(_that.level,_that.message);case CoreEvent_Denied():
return denied(_that.message);case CoreEvent_Failed():
return failed(_that.message);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( NetworkTelemetry telemetry)?  network,TResult? Function()?  accessChanged,TResult? Function( CoreSessionState state,  String? connectedIdentityId)?  state,TResult? Function( List<ServerProfileView> profiles)?  servers,TResult? Function( IdentityListView list)?  identities,TResult? Function( bool locked)?  secretsStoreState,TResult? Function( String serverId,  ConnectPasswordKindView kind)?  connectPasswordRequired,TResult? Function( String serverId,  Uint8List? bytes)?  serverIconUpdated,TResult? Function( String uid)?  avatarUpdated,TResult? Function( List<ChannelView> channels,  List<ClientView> clients)?  snapshot,TResult? Function( List<ChannelView> channels)?  channels,TResult? Function( List<int> channelIds)?  channelDescriptionsInvalidated,TResult? Function( List<TypingPeerView> peers)?  typing,TResult? Function( List<CoreMessage> messages,  bool hasMore,  int? oldestCursor)?  history,TResult? Function( int seq,  int historyCursor,  String from,  String fromUid,  int fromId,  String message,  int targetMode,  int targetId,  String peerUid,  bool fromSelf,  int at)?  textMessage,TResult? Function( String from,  String message)?  poked,TResult? Function( ClientView client)?  clientJoined,TResult? Function( int id)?  clientLeft,TResult? Function( ClientView client)?  clientMoved,TResult? Function( ClientView client)?  clientUpdated,TResult? Function( CoreKickKind kind,  String invokerName,  String reason,  int? banDurationMs)?  kicked,TResult? Function( CoreVoiceState state)?  voice,TResult? Function( List<CoreMemberAudioOverride> overrides)?  memberAudioChanged,TResult? Function( CoreSoundCuesSettings settings)?  soundCuesChanged,TResult? Function( bool input,  bool output)?  audioDevicesReset,TResult? Function()?  audioDevicesChanged,TResult? Function( Int32List clientIds)?  speaking,TResult? Function( bool speaking)?  selfSpeaking,TResult? Function( double mic,  double received)?  levels,TResult? Function( String identityId,  int from,  int to)?  identityUpgrade,TResult? Function( String identityId,  int level)?  identityUpgraded,TResult? Function( int id,  CoreTransferDirection direction,  String remotePath,  int total)?  transferStarted,TResult? Function( int id,  int transferred,  int total)?  transferProgress,TResult? Function( int id,  String? error,  bool cancelled)?  transferFinished,TResult? Function( List<StreamView> streams,  String? watching)?  streams,TResult? Function( String streamId,  int sourceClientId,  String sdp)?  streamOffer,TResult? Function( String streamId,  int sourceClientId,  String sdp,  String? mid,  int? mLine)?  streamIceCandidate,TResult? Function( String streamId,  StreamEndReason reason)?  streamEnded,TResult? Function( String streamId)?  screenSharePublished,TResult? Function()?  screenShareStopped,TResult? Function( String streamId,  int viewerClid)?  streamViewerJoinRequested,TResult? Function( String streamId,  int viewerClid,  PublisherSignal signal)?  publisherSignalReceived,TResult? Function( String streamId,  int viewerClid)?  streamViewerLeft,TResult? Function( String level,  String message)?  log,TResult? Function( String message)?  denied,TResult? Function( String message)?  failed,}) {final _that = this;
switch (_that) {
case CoreEvent_Network() when network != null:
return network(_that.telemetry);case CoreEvent_AccessChanged() when accessChanged != null:
return accessChanged();case CoreEvent_State() when state != null:
return state(_that.state,_that.connectedIdentityId);case CoreEvent_Servers() when servers != null:
return servers(_that.profiles);case CoreEvent_Identities() when identities != null:
return identities(_that.list);case CoreEvent_SecretsStoreState() when secretsStoreState != null:
return secretsStoreState(_that.locked);case CoreEvent_ConnectPasswordRequired() when connectPasswordRequired != null:
return connectPasswordRequired(_that.serverId,_that.kind);case CoreEvent_ServerIconUpdated() when serverIconUpdated != null:
return serverIconUpdated(_that.serverId,_that.bytes);case CoreEvent_AvatarUpdated() when avatarUpdated != null:
return avatarUpdated(_that.uid);case CoreEvent_Snapshot() when snapshot != null:
return snapshot(_that.channels,_that.clients);case CoreEvent_Channels() when channels != null:
return channels(_that.channels);case CoreEvent_ChannelDescriptionsInvalidated() when channelDescriptionsInvalidated != null:
return channelDescriptionsInvalidated(_that.channelIds);case CoreEvent_Typing() when typing != null:
return typing(_that.peers);case CoreEvent_History() when history != null:
return history(_that.messages,_that.hasMore,_that.oldestCursor);case CoreEvent_TextMessage() when textMessage != null:
return textMessage(_that.seq,_that.historyCursor,_that.from,_that.fromUid,_that.fromId,_that.message,_that.targetMode,_that.targetId,_that.peerUid,_that.fromSelf,_that.at);case CoreEvent_Poked() when poked != null:
return poked(_that.from,_that.message);case CoreEvent_ClientJoined() when clientJoined != null:
return clientJoined(_that.client);case CoreEvent_ClientLeft() when clientLeft != null:
return clientLeft(_that.id);case CoreEvent_ClientMoved() when clientMoved != null:
return clientMoved(_that.client);case CoreEvent_ClientUpdated() when clientUpdated != null:
return clientUpdated(_that.client);case CoreEvent_Kicked() when kicked != null:
return kicked(_that.kind,_that.invokerName,_that.reason,_that.banDurationMs);case CoreEvent_Voice() when voice != null:
return voice(_that.state);case CoreEvent_MemberAudioChanged() when memberAudioChanged != null:
return memberAudioChanged(_that.overrides);case CoreEvent_SoundCuesChanged() when soundCuesChanged != null:
return soundCuesChanged(_that.settings);case CoreEvent_AudioDevicesReset() when audioDevicesReset != null:
return audioDevicesReset(_that.input,_that.output);case CoreEvent_AudioDevicesChanged() when audioDevicesChanged != null:
return audioDevicesChanged();case CoreEvent_Speaking() when speaking != null:
return speaking(_that.clientIds);case CoreEvent_SelfSpeaking() when selfSpeaking != null:
return selfSpeaking(_that.speaking);case CoreEvent_Levels() when levels != null:
return levels(_that.mic,_that.received);case CoreEvent_IdentityUpgrade() when identityUpgrade != null:
return identityUpgrade(_that.identityId,_that.from,_that.to);case CoreEvent_IdentityUpgraded() when identityUpgraded != null:
return identityUpgraded(_that.identityId,_that.level);case CoreEvent_TransferStarted() when transferStarted != null:
return transferStarted(_that.id,_that.direction,_that.remotePath,_that.total);case CoreEvent_TransferProgress() when transferProgress != null:
return transferProgress(_that.id,_that.transferred,_that.total);case CoreEvent_TransferFinished() when transferFinished != null:
return transferFinished(_that.id,_that.error,_that.cancelled);case CoreEvent_Streams() when streams != null:
return streams(_that.streams,_that.watching);case CoreEvent_StreamOffer() when streamOffer != null:
return streamOffer(_that.streamId,_that.sourceClientId,_that.sdp);case CoreEvent_StreamIceCandidate() when streamIceCandidate != null:
return streamIceCandidate(_that.streamId,_that.sourceClientId,_that.sdp,_that.mid,_that.mLine);case CoreEvent_StreamEnded() when streamEnded != null:
return streamEnded(_that.streamId,_that.reason);case CoreEvent_ScreenSharePublished() when screenSharePublished != null:
return screenSharePublished(_that.streamId);case CoreEvent_ScreenShareStopped() when screenShareStopped != null:
return screenShareStopped();case CoreEvent_StreamViewerJoinRequested() when streamViewerJoinRequested != null:
return streamViewerJoinRequested(_that.streamId,_that.viewerClid);case CoreEvent_PublisherSignalReceived() when publisherSignalReceived != null:
return publisherSignalReceived(_that.streamId,_that.viewerClid,_that.signal);case CoreEvent_StreamViewerLeft() when streamViewerLeft != null:
return streamViewerLeft(_that.streamId,_that.viewerClid);case CoreEvent_Log() when log != null:
return log(_that.level,_that.message);case CoreEvent_Denied() when denied != null:
return denied(_that.message);case CoreEvent_Failed() when failed != null:
return failed(_that.message);case _:
  return null;

}
}

}

/// @nodoc


class CoreEvent_Network extends CoreEvent {
  const CoreEvent_Network({required this.telemetry}): super._();
  

 final  NetworkTelemetry telemetry;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_NetworkCopyWith<CoreEvent_Network> get copyWith => _$CoreEvent_NetworkCopyWithImpl<CoreEvent_Network>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Network&&(identical(other.telemetry, telemetry) || other.telemetry == telemetry));
}


@override
int get hashCode {
    return Object.hash(runtimeType,telemetry);
}

@override
String toString() {
    return 'CoreEvent.network(telemetry: $telemetry)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_NetworkCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_NetworkCopyWith(CoreEvent_Network value, $Res Function(CoreEvent_Network) _then) = _$CoreEvent_NetworkCopyWithImpl;
@useResult
$Res call({
 NetworkTelemetry telemetry
});




}
/// @nodoc
class _$CoreEvent_NetworkCopyWithImpl<$Res>
    implements $CoreEvent_NetworkCopyWith<$Res> {
  _$CoreEvent_NetworkCopyWithImpl(this._self, this._then);

  final CoreEvent_Network _self;
  final $Res Function(CoreEvent_Network) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? telemetry = null,}) {
  return _then(CoreEvent_Network(
telemetry: null == telemetry ? _self.telemetry : telemetry // ignore: cast_nullable_to_non_nullable
as NetworkTelemetry,
  ));
}


}

/// @nodoc


class CoreEvent_AccessChanged extends CoreEvent {
  const CoreEvent_AccessChanged(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_AccessChanged);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreEvent.accessChanged()';
}


}




/// @nodoc


class CoreEvent_State extends CoreEvent {
  const CoreEvent_State({required this.state, this.connectedIdentityId}): super._();
  

 final  CoreSessionState state;
 final  String? connectedIdentityId;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_StateCopyWith<CoreEvent_State> get copyWith => _$CoreEvent_StateCopyWithImpl<CoreEvent_State>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_State&&(identical(other.state, state) || other.state == state)&&(identical(other.connectedIdentityId, connectedIdentityId) || other.connectedIdentityId == connectedIdentityId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,state,connectedIdentityId);
}

@override
String toString() {
    return 'CoreEvent.state(state: $state, connectedIdentityId: $connectedIdentityId)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_StateCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_StateCopyWith(CoreEvent_State value, $Res Function(CoreEvent_State) _then) = _$CoreEvent_StateCopyWithImpl;
@useResult
$Res call({
 CoreSessionState state, String? connectedIdentityId
});


$CoreSessionStateCopyWith<$Res> get state;

}
/// @nodoc
class _$CoreEvent_StateCopyWithImpl<$Res>
    implements $CoreEvent_StateCopyWith<$Res> {
  _$CoreEvent_StateCopyWithImpl(this._self, this._then);

  final CoreEvent_State _self;
  final $Res Function(CoreEvent_State) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? state = null,Object? connectedIdentityId = freezed,}) {
  return _then(CoreEvent_State(
state: null == state ? _self.state : state // ignore: cast_nullable_to_non_nullable
as CoreSessionState,connectedIdentityId: freezed == connectedIdentityId ? _self.connectedIdentityId : connectedIdentityId // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$CoreSessionStateCopyWith<$Res> get state {
  
  return $CoreSessionStateCopyWith<$Res>(_self.state, (value) {
    return _then(_self.copyWith(state: value));
  });
}
}

/// @nodoc


class CoreEvent_Servers extends CoreEvent {
  const CoreEvent_Servers({required  List<ServerProfileView> profiles}): _profiles = profiles,super._();
  

 final  List<ServerProfileView> _profiles;
 List<ServerProfileView> get profiles {
  if (_profiles is EqualUnmodifiableListView) return _profiles;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_profiles);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ServersCopyWith<CoreEvent_Servers> get copyWith => _$CoreEvent_ServersCopyWithImpl<CoreEvent_Servers>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Servers&&const DeepCollectionEquality().equals(other.profiles, _profiles));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_profiles));
}

@override
String toString() {
    return 'CoreEvent.servers(profiles: $profiles)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ServersCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ServersCopyWith(CoreEvent_Servers value, $Res Function(CoreEvent_Servers) _then) = _$CoreEvent_ServersCopyWithImpl;
@useResult
$Res call({
 List<ServerProfileView> profiles
});




}
/// @nodoc
class _$CoreEvent_ServersCopyWithImpl<$Res>
    implements $CoreEvent_ServersCopyWith<$Res> {
  _$CoreEvent_ServersCopyWithImpl(this._self, this._then);

  final CoreEvent_Servers _self;
  final $Res Function(CoreEvent_Servers) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? profiles = null,}) {
  return _then(CoreEvent_Servers(
profiles: null == profiles ? _self._profiles : profiles // ignore: cast_nullable_to_non_nullable
as List<ServerProfileView>,
  ));
}


}

/// @nodoc


class CoreEvent_Identities extends CoreEvent {
  const CoreEvent_Identities({required this.list}): super._();
  

 final  IdentityListView list;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_IdentitiesCopyWith<CoreEvent_Identities> get copyWith => _$CoreEvent_IdentitiesCopyWithImpl<CoreEvent_Identities>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Identities&&(identical(other.list, list) || other.list == list));
}


@override
int get hashCode {
    return Object.hash(runtimeType,list);
}

@override
String toString() {
    return 'CoreEvent.identities(list: $list)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_IdentitiesCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_IdentitiesCopyWith(CoreEvent_Identities value, $Res Function(CoreEvent_Identities) _then) = _$CoreEvent_IdentitiesCopyWithImpl;
@useResult
$Res call({
 IdentityListView list
});




}
/// @nodoc
class _$CoreEvent_IdentitiesCopyWithImpl<$Res>
    implements $CoreEvent_IdentitiesCopyWith<$Res> {
  _$CoreEvent_IdentitiesCopyWithImpl(this._self, this._then);

  final CoreEvent_Identities _self;
  final $Res Function(CoreEvent_Identities) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? list = null,}) {
  return _then(CoreEvent_Identities(
list: null == list ? _self.list : list // ignore: cast_nullable_to_non_nullable
as IdentityListView,
  ));
}


}

/// @nodoc


class CoreEvent_SecretsStoreState extends CoreEvent {
  const CoreEvent_SecretsStoreState({required this.locked}): super._();
  

 final  bool locked;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_SecretsStoreStateCopyWith<CoreEvent_SecretsStoreState> get copyWith => _$CoreEvent_SecretsStoreStateCopyWithImpl<CoreEvent_SecretsStoreState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_SecretsStoreState&&(identical(other.locked, locked) || other.locked == locked));
}


@override
int get hashCode {
    return Object.hash(runtimeType,locked);
}

@override
String toString() {
    return 'CoreEvent.secretsStoreState(locked: $locked)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_SecretsStoreStateCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_SecretsStoreStateCopyWith(CoreEvent_SecretsStoreState value, $Res Function(CoreEvent_SecretsStoreState) _then) = _$CoreEvent_SecretsStoreStateCopyWithImpl;
@useResult
$Res call({
 bool locked
});




}
/// @nodoc
class _$CoreEvent_SecretsStoreStateCopyWithImpl<$Res>
    implements $CoreEvent_SecretsStoreStateCopyWith<$Res> {
  _$CoreEvent_SecretsStoreStateCopyWithImpl(this._self, this._then);

  final CoreEvent_SecretsStoreState _self;
  final $Res Function(CoreEvent_SecretsStoreState) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? locked = null,}) {
  return _then(CoreEvent_SecretsStoreState(
locked: null == locked ? _self.locked : locked // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class CoreEvent_ConnectPasswordRequired extends CoreEvent {
  const CoreEvent_ConnectPasswordRequired({required this.serverId, required this.kind}): super._();
  

 final  String serverId;
 final  ConnectPasswordKindView kind;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ConnectPasswordRequiredCopyWith<CoreEvent_ConnectPasswordRequired> get copyWith => _$CoreEvent_ConnectPasswordRequiredCopyWithImpl<CoreEvent_ConnectPasswordRequired>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ConnectPasswordRequired&&(identical(other.serverId, serverId) || other.serverId == serverId)&&(identical(other.kind, kind) || other.kind == kind));
}


@override
int get hashCode {
    return Object.hash(runtimeType,serverId,kind);
}

@override
String toString() {
    return 'CoreEvent.connectPasswordRequired(serverId: $serverId, kind: $kind)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ConnectPasswordRequiredCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ConnectPasswordRequiredCopyWith(CoreEvent_ConnectPasswordRequired value, $Res Function(CoreEvent_ConnectPasswordRequired) _then) = _$CoreEvent_ConnectPasswordRequiredCopyWithImpl;
@useResult
$Res call({
 String serverId, ConnectPasswordKindView kind
});




}
/// @nodoc
class _$CoreEvent_ConnectPasswordRequiredCopyWithImpl<$Res>
    implements $CoreEvent_ConnectPasswordRequiredCopyWith<$Res> {
  _$CoreEvent_ConnectPasswordRequiredCopyWithImpl(this._self, this._then);

  final CoreEvent_ConnectPasswordRequired _self;
  final $Res Function(CoreEvent_ConnectPasswordRequired) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? serverId = null,Object? kind = null,}) {
  return _then(CoreEvent_ConnectPasswordRequired(
serverId: null == serverId ? _self.serverId : serverId // ignore: cast_nullable_to_non_nullable
as String,kind: null == kind ? _self.kind : kind // ignore: cast_nullable_to_non_nullable
as ConnectPasswordKindView,
  ));
}


}

/// @nodoc


class CoreEvent_ServerIconUpdated extends CoreEvent {
  const CoreEvent_ServerIconUpdated({required this.serverId, this.bytes}): super._();
  

 final  String serverId;
 final  Uint8List? bytes;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ServerIconUpdatedCopyWith<CoreEvent_ServerIconUpdated> get copyWith => _$CoreEvent_ServerIconUpdatedCopyWithImpl<CoreEvent_ServerIconUpdated>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ServerIconUpdated&&(identical(other.serverId, serverId) || other.serverId == serverId)&&const DeepCollectionEquality().equals(other.bytes, bytes));
}


@override
int get hashCode {
    return Object.hash(runtimeType,serverId,const DeepCollectionEquality().hash(bytes));
}

@override
String toString() {
    return 'CoreEvent.serverIconUpdated(serverId: $serverId, bytes: $bytes)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ServerIconUpdatedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ServerIconUpdatedCopyWith(CoreEvent_ServerIconUpdated value, $Res Function(CoreEvent_ServerIconUpdated) _then) = _$CoreEvent_ServerIconUpdatedCopyWithImpl;
@useResult
$Res call({
 String serverId, Uint8List? bytes
});




}
/// @nodoc
class _$CoreEvent_ServerIconUpdatedCopyWithImpl<$Res>
    implements $CoreEvent_ServerIconUpdatedCopyWith<$Res> {
  _$CoreEvent_ServerIconUpdatedCopyWithImpl(this._self, this._then);

  final CoreEvent_ServerIconUpdated _self;
  final $Res Function(CoreEvent_ServerIconUpdated) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? serverId = null,Object? bytes = freezed,}) {
  return _then(CoreEvent_ServerIconUpdated(
serverId: null == serverId ? _self.serverId : serverId // ignore: cast_nullable_to_non_nullable
as String,bytes: freezed == bytes ? _self.bytes : bytes // ignore: cast_nullable_to_non_nullable
as Uint8List?,
  ));
}


}

/// @nodoc


class CoreEvent_AvatarUpdated extends CoreEvent {
  const CoreEvent_AvatarUpdated({required this.uid}): super._();
  

 final  String uid;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_AvatarUpdatedCopyWith<CoreEvent_AvatarUpdated> get copyWith => _$CoreEvent_AvatarUpdatedCopyWithImpl<CoreEvent_AvatarUpdated>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_AvatarUpdated&&(identical(other.uid, uid) || other.uid == uid));
}


@override
int get hashCode {
    return Object.hash(runtimeType,uid);
}

@override
String toString() {
    return 'CoreEvent.avatarUpdated(uid: $uid)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_AvatarUpdatedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_AvatarUpdatedCopyWith(CoreEvent_AvatarUpdated value, $Res Function(CoreEvent_AvatarUpdated) _then) = _$CoreEvent_AvatarUpdatedCopyWithImpl;
@useResult
$Res call({
 String uid
});




}
/// @nodoc
class _$CoreEvent_AvatarUpdatedCopyWithImpl<$Res>
    implements $CoreEvent_AvatarUpdatedCopyWith<$Res> {
  _$CoreEvent_AvatarUpdatedCopyWithImpl(this._self, this._then);

  final CoreEvent_AvatarUpdated _self;
  final $Res Function(CoreEvent_AvatarUpdated) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? uid = null,}) {
  return _then(CoreEvent_AvatarUpdated(
uid: null == uid ? _self.uid : uid // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreEvent_Snapshot extends CoreEvent {
  const CoreEvent_Snapshot({required  List<ChannelView> channels, required  List<ClientView> clients}): _channels = channels,_clients = clients,super._();
  

 final  List<ChannelView> _channels;
 List<ChannelView> get channels {
  if (_channels is EqualUnmodifiableListView) return _channels;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_channels);
}

 final  List<ClientView> _clients;
 List<ClientView> get clients {
  if (_clients is EqualUnmodifiableListView) return _clients;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_clients);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_SnapshotCopyWith<CoreEvent_Snapshot> get copyWith => _$CoreEvent_SnapshotCopyWithImpl<CoreEvent_Snapshot>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Snapshot&&const DeepCollectionEquality().equals(other.channels, _channels)&&const DeepCollectionEquality().equals(other.clients, _clients));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_channels),const DeepCollectionEquality().hash(_clients));
}

@override
String toString() {
    return 'CoreEvent.snapshot(channels: $channels, clients: $clients)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_SnapshotCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_SnapshotCopyWith(CoreEvent_Snapshot value, $Res Function(CoreEvent_Snapshot) _then) = _$CoreEvent_SnapshotCopyWithImpl;
@useResult
$Res call({
 List<ChannelView> channels, List<ClientView> clients
});




}
/// @nodoc
class _$CoreEvent_SnapshotCopyWithImpl<$Res>
    implements $CoreEvent_SnapshotCopyWith<$Res> {
  _$CoreEvent_SnapshotCopyWithImpl(this._self, this._then);

  final CoreEvent_Snapshot _self;
  final $Res Function(CoreEvent_Snapshot) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? channels = null,Object? clients = null,}) {
  return _then(CoreEvent_Snapshot(
channels: null == channels ? _self._channels : channels // ignore: cast_nullable_to_non_nullable
as List<ChannelView>,clients: null == clients ? _self._clients : clients // ignore: cast_nullable_to_non_nullable
as List<ClientView>,
  ));
}


}

/// @nodoc


class CoreEvent_Channels extends CoreEvent {
  const CoreEvent_Channels({required  List<ChannelView> channels}): _channels = channels,super._();
  

 final  List<ChannelView> _channels;
 List<ChannelView> get channels {
  if (_channels is EqualUnmodifiableListView) return _channels;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_channels);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ChannelsCopyWith<CoreEvent_Channels> get copyWith => _$CoreEvent_ChannelsCopyWithImpl<CoreEvent_Channels>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Channels&&const DeepCollectionEquality().equals(other.channels, _channels));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_channels));
}

@override
String toString() {
    return 'CoreEvent.channels(channels: $channels)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ChannelsCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ChannelsCopyWith(CoreEvent_Channels value, $Res Function(CoreEvent_Channels) _then) = _$CoreEvent_ChannelsCopyWithImpl;
@useResult
$Res call({
 List<ChannelView> channels
});




}
/// @nodoc
class _$CoreEvent_ChannelsCopyWithImpl<$Res>
    implements $CoreEvent_ChannelsCopyWith<$Res> {
  _$CoreEvent_ChannelsCopyWithImpl(this._self, this._then);

  final CoreEvent_Channels _self;
  final $Res Function(CoreEvent_Channels) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? channels = null,}) {
  return _then(CoreEvent_Channels(
channels: null == channels ? _self._channels : channels // ignore: cast_nullable_to_non_nullable
as List<ChannelView>,
  ));
}


}

/// @nodoc


class CoreEvent_ChannelDescriptionsInvalidated extends CoreEvent {
  const CoreEvent_ChannelDescriptionsInvalidated({required  List<int> channelIds}): _channelIds = channelIds,super._();
  

 final  List<int> _channelIds;
 List<int> get channelIds {
  if (_channelIds is EqualUnmodifiableListView) return _channelIds;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_channelIds);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ChannelDescriptionsInvalidatedCopyWith<CoreEvent_ChannelDescriptionsInvalidated> get copyWith => _$CoreEvent_ChannelDescriptionsInvalidatedCopyWithImpl<CoreEvent_ChannelDescriptionsInvalidated>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ChannelDescriptionsInvalidated&&const DeepCollectionEquality().equals(other.channelIds, _channelIds));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_channelIds));
}

@override
String toString() {
    return 'CoreEvent.channelDescriptionsInvalidated(channelIds: $channelIds)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ChannelDescriptionsInvalidatedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ChannelDescriptionsInvalidatedCopyWith(CoreEvent_ChannelDescriptionsInvalidated value, $Res Function(CoreEvent_ChannelDescriptionsInvalidated) _then) = _$CoreEvent_ChannelDescriptionsInvalidatedCopyWithImpl;
@useResult
$Res call({
 List<int> channelIds
});




}
/// @nodoc
class _$CoreEvent_ChannelDescriptionsInvalidatedCopyWithImpl<$Res>
    implements $CoreEvent_ChannelDescriptionsInvalidatedCopyWith<$Res> {
  _$CoreEvent_ChannelDescriptionsInvalidatedCopyWithImpl(this._self, this._then);

  final CoreEvent_ChannelDescriptionsInvalidated _self;
  final $Res Function(CoreEvent_ChannelDescriptionsInvalidated) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? channelIds = null,}) {
  return _then(CoreEvent_ChannelDescriptionsInvalidated(
channelIds: null == channelIds ? _self._channelIds : channelIds // ignore: cast_nullable_to_non_nullable
as List<int>,
  ));
}


}

/// @nodoc


class CoreEvent_Typing extends CoreEvent {
  const CoreEvent_Typing({required  List<TypingPeerView> peers}): _peers = peers,super._();
  

 final  List<TypingPeerView> _peers;
 List<TypingPeerView> get peers {
  if (_peers is EqualUnmodifiableListView) return _peers;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_peers);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_TypingCopyWith<CoreEvent_Typing> get copyWith => _$CoreEvent_TypingCopyWithImpl<CoreEvent_Typing>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Typing&&const DeepCollectionEquality().equals(other.peers, _peers));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_peers));
}

@override
String toString() {
    return 'CoreEvent.typing(peers: $peers)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_TypingCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_TypingCopyWith(CoreEvent_Typing value, $Res Function(CoreEvent_Typing) _then) = _$CoreEvent_TypingCopyWithImpl;
@useResult
$Res call({
 List<TypingPeerView> peers
});




}
/// @nodoc
class _$CoreEvent_TypingCopyWithImpl<$Res>
    implements $CoreEvent_TypingCopyWith<$Res> {
  _$CoreEvent_TypingCopyWithImpl(this._self, this._then);

  final CoreEvent_Typing _self;
  final $Res Function(CoreEvent_Typing) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? peers = null,}) {
  return _then(CoreEvent_Typing(
peers: null == peers ? _self._peers : peers // ignore: cast_nullable_to_non_nullable
as List<TypingPeerView>,
  ));
}


}

/// @nodoc


class CoreEvent_History extends CoreEvent {
  const CoreEvent_History({required  List<CoreMessage> messages, this.hasMore = false, this.oldestCursor}): _messages = messages,super._();
  

 final  List<CoreMessage> _messages;
 List<CoreMessage> get messages {
  if (_messages is EqualUnmodifiableListView) return _messages;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_messages);
}

@JsonKey() final  bool hasMore;
 final  int? oldestCursor;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_HistoryCopyWith<CoreEvent_History> get copyWith => _$CoreEvent_HistoryCopyWithImpl<CoreEvent_History>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_History&&const DeepCollectionEquality().equals(other.messages, _messages)&&(identical(other.hasMore, hasMore) || other.hasMore == hasMore)&&(identical(other.oldestCursor, oldestCursor) || other.oldestCursor == oldestCursor));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_messages),hasMore,oldestCursor);
}

@override
String toString() {
    return 'CoreEvent.history(messages: $messages, hasMore: $hasMore, oldestCursor: $oldestCursor)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_HistoryCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_HistoryCopyWith(CoreEvent_History value, $Res Function(CoreEvent_History) _then) = _$CoreEvent_HistoryCopyWithImpl;
@useResult
$Res call({
 List<CoreMessage> messages, bool hasMore, int? oldestCursor
});




}
/// @nodoc
class _$CoreEvent_HistoryCopyWithImpl<$Res>
    implements $CoreEvent_HistoryCopyWith<$Res> {
  _$CoreEvent_HistoryCopyWithImpl(this._self, this._then);

  final CoreEvent_History _self;
  final $Res Function(CoreEvent_History) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? messages = null,Object? hasMore = null,Object? oldestCursor = freezed,}) {
  return _then(CoreEvent_History(
messages: null == messages ? _self._messages : messages // ignore: cast_nullable_to_non_nullable
as List<CoreMessage>,hasMore: null == hasMore ? _self.hasMore : hasMore // ignore: cast_nullable_to_non_nullable
as bool,oldestCursor: freezed == oldestCursor ? _self.oldestCursor : oldestCursor // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class CoreEvent_TextMessage extends CoreEvent {
  const CoreEvent_TextMessage({this.seq = 0, this.historyCursor = 0, required this.from, required this.fromUid, required this.fromId, required this.message, required this.targetMode, required this.targetId, required this.peerUid, this.fromSelf = false, required this.at}): super._();
  

@JsonKey() final  int seq;
@JsonKey() final  int historyCursor;
 final  String from;
 final  String fromUid;
 final  int fromId;
 final  String message;
 final  int targetMode;
 final  int targetId;
/// 私聊对话的另一方 UID；频道与服务器广播为空。
 final  String peerUid;
@JsonKey() final  bool fromSelf;
 final  int at;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_TextMessageCopyWith<CoreEvent_TextMessage> get copyWith => _$CoreEvent_TextMessageCopyWithImpl<CoreEvent_TextMessage>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_TextMessage&&(identical(other.seq, seq) || other.seq == seq)&&(identical(other.historyCursor, historyCursor) || other.historyCursor == historyCursor)&&(identical(other.from, from) || other.from == from)&&(identical(other.fromUid, fromUid) || other.fromUid == fromUid)&&(identical(other.fromId, fromId) || other.fromId == fromId)&&(identical(other.message, message) || other.message == message)&&(identical(other.targetMode, targetMode) || other.targetMode == targetMode)&&(identical(other.targetId, targetId) || other.targetId == targetId)&&(identical(other.peerUid, peerUid) || other.peerUid == peerUid)&&(identical(other.fromSelf, fromSelf) || other.fromSelf == fromSelf)&&(identical(other.at, at) || other.at == at));
}


@override
int get hashCode {
    return Object.hash(runtimeType,seq,historyCursor,from,fromUid,fromId,message,targetMode,targetId,peerUid,fromSelf,at);
}

@override
String toString() {
    return 'CoreEvent.textMessage(seq: $seq, historyCursor: $historyCursor, from: $from, fromUid: $fromUid, fromId: $fromId, message: $message, targetMode: $targetMode, targetId: $targetId, peerUid: $peerUid, fromSelf: $fromSelf, at: $at)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_TextMessageCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_TextMessageCopyWith(CoreEvent_TextMessage value, $Res Function(CoreEvent_TextMessage) _then) = _$CoreEvent_TextMessageCopyWithImpl;
@useResult
$Res call({
 int seq, int historyCursor, String from, String fromUid, int fromId, String message, int targetMode, int targetId, String peerUid, bool fromSelf, int at
});




}
/// @nodoc
class _$CoreEvent_TextMessageCopyWithImpl<$Res>
    implements $CoreEvent_TextMessageCopyWith<$Res> {
  _$CoreEvent_TextMessageCopyWithImpl(this._self, this._then);

  final CoreEvent_TextMessage _self;
  final $Res Function(CoreEvent_TextMessage) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? seq = null,Object? historyCursor = null,Object? from = null,Object? fromUid = null,Object? fromId = null,Object? message = null,Object? targetMode = null,Object? targetId = null,Object? peerUid = null,Object? fromSelf = null,Object? at = null,}) {
  return _then(CoreEvent_TextMessage(
seq: null == seq ? _self.seq : seq // ignore: cast_nullable_to_non_nullable
as int,historyCursor: null == historyCursor ? _self.historyCursor : historyCursor // ignore: cast_nullable_to_non_nullable
as int,from: null == from ? _self.from : from // ignore: cast_nullable_to_non_nullable
as String,fromUid: null == fromUid ? _self.fromUid : fromUid // ignore: cast_nullable_to_non_nullable
as String,fromId: null == fromId ? _self.fromId : fromId // ignore: cast_nullable_to_non_nullable
as int,message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,targetMode: null == targetMode ? _self.targetMode : targetMode // ignore: cast_nullable_to_non_nullable
as int,targetId: null == targetId ? _self.targetId : targetId // ignore: cast_nullable_to_non_nullable
as int,peerUid: null == peerUid ? _self.peerUid : peerUid // ignore: cast_nullable_to_non_nullable
as String,fromSelf: null == fromSelf ? _self.fromSelf : fromSelf // ignore: cast_nullable_to_non_nullable
as bool,at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_Poked extends CoreEvent {
  const CoreEvent_Poked({required this.from, required this.message}): super._();
  

 final  String from;
 final  String message;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_PokedCopyWith<CoreEvent_Poked> get copyWith => _$CoreEvent_PokedCopyWithImpl<CoreEvent_Poked>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Poked&&(identical(other.from, from) || other.from == from)&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,from,message);
}

@override
String toString() {
    return 'CoreEvent.poked(from: $from, message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_PokedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_PokedCopyWith(CoreEvent_Poked value, $Res Function(CoreEvent_Poked) _then) = _$CoreEvent_PokedCopyWithImpl;
@useResult
$Res call({
 String from, String message
});




}
/// @nodoc
class _$CoreEvent_PokedCopyWithImpl<$Res>
    implements $CoreEvent_PokedCopyWith<$Res> {
  _$CoreEvent_PokedCopyWithImpl(this._self, this._then);

  final CoreEvent_Poked _self;
  final $Res Function(CoreEvent_Poked) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? from = null,Object? message = null,}) {
  return _then(CoreEvent_Poked(
from: null == from ? _self.from : from // ignore: cast_nullable_to_non_nullable
as String,message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreEvent_ClientJoined extends CoreEvent {
  const CoreEvent_ClientJoined({required this.client}): super._();
  

 final  ClientView client;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ClientJoinedCopyWith<CoreEvent_ClientJoined> get copyWith => _$CoreEvent_ClientJoinedCopyWithImpl<CoreEvent_ClientJoined>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ClientJoined&&(identical(other.client, client) || other.client == client));
}


@override
int get hashCode {
    return Object.hash(runtimeType,client);
}

@override
String toString() {
    return 'CoreEvent.clientJoined(client: $client)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ClientJoinedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ClientJoinedCopyWith(CoreEvent_ClientJoined value, $Res Function(CoreEvent_ClientJoined) _then) = _$CoreEvent_ClientJoinedCopyWithImpl;
@useResult
$Res call({
 ClientView client
});




}
/// @nodoc
class _$CoreEvent_ClientJoinedCopyWithImpl<$Res>
    implements $CoreEvent_ClientJoinedCopyWith<$Res> {
  _$CoreEvent_ClientJoinedCopyWithImpl(this._self, this._then);

  final CoreEvent_ClientJoined _self;
  final $Res Function(CoreEvent_ClientJoined) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? client = null,}) {
  return _then(CoreEvent_ClientJoined(
client: null == client ? _self.client : client // ignore: cast_nullable_to_non_nullable
as ClientView,
  ));
}


}

/// @nodoc


class CoreEvent_ClientLeft extends CoreEvent {
  const CoreEvent_ClientLeft({required this.id}): super._();
  

 final  int id;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ClientLeftCopyWith<CoreEvent_ClientLeft> get copyWith => _$CoreEvent_ClientLeftCopyWithImpl<CoreEvent_ClientLeft>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ClientLeft&&(identical(other.id, id) || other.id == id));
}


@override
int get hashCode {
    return Object.hash(runtimeType,id);
}

@override
String toString() {
    return 'CoreEvent.clientLeft(id: $id)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ClientLeftCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ClientLeftCopyWith(CoreEvent_ClientLeft value, $Res Function(CoreEvent_ClientLeft) _then) = _$CoreEvent_ClientLeftCopyWithImpl;
@useResult
$Res call({
 int id
});




}
/// @nodoc
class _$CoreEvent_ClientLeftCopyWithImpl<$Res>
    implements $CoreEvent_ClientLeftCopyWith<$Res> {
  _$CoreEvent_ClientLeftCopyWithImpl(this._self, this._then);

  final CoreEvent_ClientLeft _self;
  final $Res Function(CoreEvent_ClientLeft) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,}) {
  return _then(CoreEvent_ClientLeft(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_ClientMoved extends CoreEvent {
  const CoreEvent_ClientMoved({required this.client}): super._();
  

 final  ClientView client;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ClientMovedCopyWith<CoreEvent_ClientMoved> get copyWith => _$CoreEvent_ClientMovedCopyWithImpl<CoreEvent_ClientMoved>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ClientMoved&&(identical(other.client, client) || other.client == client));
}


@override
int get hashCode {
    return Object.hash(runtimeType,client);
}

@override
String toString() {
    return 'CoreEvent.clientMoved(client: $client)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ClientMovedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ClientMovedCopyWith(CoreEvent_ClientMoved value, $Res Function(CoreEvent_ClientMoved) _then) = _$CoreEvent_ClientMovedCopyWithImpl;
@useResult
$Res call({
 ClientView client
});




}
/// @nodoc
class _$CoreEvent_ClientMovedCopyWithImpl<$Res>
    implements $CoreEvent_ClientMovedCopyWith<$Res> {
  _$CoreEvent_ClientMovedCopyWithImpl(this._self, this._then);

  final CoreEvent_ClientMoved _self;
  final $Res Function(CoreEvent_ClientMoved) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? client = null,}) {
  return _then(CoreEvent_ClientMoved(
client: null == client ? _self.client : client // ignore: cast_nullable_to_non_nullable
as ClientView,
  ));
}


}

/// @nodoc


class CoreEvent_ClientUpdated extends CoreEvent {
  const CoreEvent_ClientUpdated({required this.client}): super._();
  

 final  ClientView client;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ClientUpdatedCopyWith<CoreEvent_ClientUpdated> get copyWith => _$CoreEvent_ClientUpdatedCopyWithImpl<CoreEvent_ClientUpdated>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ClientUpdated&&(identical(other.client, client) || other.client == client));
}


@override
int get hashCode {
    return Object.hash(runtimeType,client);
}

@override
String toString() {
    return 'CoreEvent.clientUpdated(client: $client)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ClientUpdatedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ClientUpdatedCopyWith(CoreEvent_ClientUpdated value, $Res Function(CoreEvent_ClientUpdated) _then) = _$CoreEvent_ClientUpdatedCopyWithImpl;
@useResult
$Res call({
 ClientView client
});




}
/// @nodoc
class _$CoreEvent_ClientUpdatedCopyWithImpl<$Res>
    implements $CoreEvent_ClientUpdatedCopyWith<$Res> {
  _$CoreEvent_ClientUpdatedCopyWithImpl(this._self, this._then);

  final CoreEvent_ClientUpdated _self;
  final $Res Function(CoreEvent_ClientUpdated) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? client = null,}) {
  return _then(CoreEvent_ClientUpdated(
client: null == client ? _self.client : client // ignore: cast_nullable_to_non_nullable
as ClientView,
  ));
}


}

/// @nodoc


class CoreEvent_Kicked extends CoreEvent {
  const CoreEvent_Kicked({required this.kind, required this.invokerName, required this.reason, this.banDurationMs}): super._();
  

 final  CoreKickKind kind;
 final  String invokerName;
 final  String reason;
 final  int? banDurationMs;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_KickedCopyWith<CoreEvent_Kicked> get copyWith => _$CoreEvent_KickedCopyWithImpl<CoreEvent_Kicked>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Kicked&&(identical(other.kind, kind) || other.kind == kind)&&(identical(other.invokerName, invokerName) || other.invokerName == invokerName)&&(identical(other.reason, reason) || other.reason == reason)&&(identical(other.banDurationMs, banDurationMs) || other.banDurationMs == banDurationMs));
}


@override
int get hashCode {
    return Object.hash(runtimeType,kind,invokerName,reason,banDurationMs);
}

@override
String toString() {
    return 'CoreEvent.kicked(kind: $kind, invokerName: $invokerName, reason: $reason, banDurationMs: $banDurationMs)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_KickedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_KickedCopyWith(CoreEvent_Kicked value, $Res Function(CoreEvent_Kicked) _then) = _$CoreEvent_KickedCopyWithImpl;
@useResult
$Res call({
 CoreKickKind kind, String invokerName, String reason, int? banDurationMs
});




}
/// @nodoc
class _$CoreEvent_KickedCopyWithImpl<$Res>
    implements $CoreEvent_KickedCopyWith<$Res> {
  _$CoreEvent_KickedCopyWithImpl(this._self, this._then);

  final CoreEvent_Kicked _self;
  final $Res Function(CoreEvent_Kicked) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? kind = null,Object? invokerName = null,Object? reason = null,Object? banDurationMs = freezed,}) {
  return _then(CoreEvent_Kicked(
kind: null == kind ? _self.kind : kind // ignore: cast_nullable_to_non_nullable
as CoreKickKind,invokerName: null == invokerName ? _self.invokerName : invokerName // ignore: cast_nullable_to_non_nullable
as String,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,banDurationMs: freezed == banDurationMs ? _self.banDurationMs : banDurationMs // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class CoreEvent_Voice extends CoreEvent {
  const CoreEvent_Voice({required this.state}): super._();
  

 final  CoreVoiceState state;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_VoiceCopyWith<CoreEvent_Voice> get copyWith => _$CoreEvent_VoiceCopyWithImpl<CoreEvent_Voice>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Voice&&(identical(other.state, state) || other.state == state));
}


@override
int get hashCode {
    return Object.hash(runtimeType,state);
}

@override
String toString() {
    return 'CoreEvent.voice(state: $state)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_VoiceCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_VoiceCopyWith(CoreEvent_Voice value, $Res Function(CoreEvent_Voice) _then) = _$CoreEvent_VoiceCopyWithImpl;
@useResult
$Res call({
 CoreVoiceState state
});




}
/// @nodoc
class _$CoreEvent_VoiceCopyWithImpl<$Res>
    implements $CoreEvent_VoiceCopyWith<$Res> {
  _$CoreEvent_VoiceCopyWithImpl(this._self, this._then);

  final CoreEvent_Voice _self;
  final $Res Function(CoreEvent_Voice) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? state = null,}) {
  return _then(CoreEvent_Voice(
state: null == state ? _self.state : state // ignore: cast_nullable_to_non_nullable
as CoreVoiceState,
  ));
}


}

/// @nodoc


class CoreEvent_MemberAudioChanged extends CoreEvent {
  const CoreEvent_MemberAudioChanged({required  List<CoreMemberAudioOverride> overrides}): _overrides = overrides,super._();
  

 final  List<CoreMemberAudioOverride> _overrides;
 List<CoreMemberAudioOverride> get overrides {
  if (_overrides is EqualUnmodifiableListView) return _overrides;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_overrides);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_MemberAudioChangedCopyWith<CoreEvent_MemberAudioChanged> get copyWith => _$CoreEvent_MemberAudioChangedCopyWithImpl<CoreEvent_MemberAudioChanged>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_MemberAudioChanged&&const DeepCollectionEquality().equals(other.overrides, _overrides));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_overrides));
}

@override
String toString() {
    return 'CoreEvent.memberAudioChanged(overrides: $overrides)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_MemberAudioChangedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_MemberAudioChangedCopyWith(CoreEvent_MemberAudioChanged value, $Res Function(CoreEvent_MemberAudioChanged) _then) = _$CoreEvent_MemberAudioChangedCopyWithImpl;
@useResult
$Res call({
 List<CoreMemberAudioOverride> overrides
});




}
/// @nodoc
class _$CoreEvent_MemberAudioChangedCopyWithImpl<$Res>
    implements $CoreEvent_MemberAudioChangedCopyWith<$Res> {
  _$CoreEvent_MemberAudioChangedCopyWithImpl(this._self, this._then);

  final CoreEvent_MemberAudioChanged _self;
  final $Res Function(CoreEvent_MemberAudioChanged) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? overrides = null,}) {
  return _then(CoreEvent_MemberAudioChanged(
overrides: null == overrides ? _self._overrides : overrides // ignore: cast_nullable_to_non_nullable
as List<CoreMemberAudioOverride>,
  ));
}


}

/// @nodoc


class CoreEvent_SoundCuesChanged extends CoreEvent {
  const CoreEvent_SoundCuesChanged({required this.settings}): super._();
  

 final  CoreSoundCuesSettings settings;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_SoundCuesChangedCopyWith<CoreEvent_SoundCuesChanged> get copyWith => _$CoreEvent_SoundCuesChangedCopyWithImpl<CoreEvent_SoundCuesChanged>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_SoundCuesChanged&&(identical(other.settings, settings) || other.settings == settings));
}


@override
int get hashCode {
    return Object.hash(runtimeType,settings);
}

@override
String toString() {
    return 'CoreEvent.soundCuesChanged(settings: $settings)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_SoundCuesChangedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_SoundCuesChangedCopyWith(CoreEvent_SoundCuesChanged value, $Res Function(CoreEvent_SoundCuesChanged) _then) = _$CoreEvent_SoundCuesChangedCopyWithImpl;
@useResult
$Res call({
 CoreSoundCuesSettings settings
});




}
/// @nodoc
class _$CoreEvent_SoundCuesChangedCopyWithImpl<$Res>
    implements $CoreEvent_SoundCuesChangedCopyWith<$Res> {
  _$CoreEvent_SoundCuesChangedCopyWithImpl(this._self, this._then);

  final CoreEvent_SoundCuesChanged _self;
  final $Res Function(CoreEvent_SoundCuesChanged) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? settings = null,}) {
  return _then(CoreEvent_SoundCuesChanged(
settings: null == settings ? _self.settings : settings // ignore: cast_nullable_to_non_nullable
as CoreSoundCuesSettings,
  ));
}


}

/// @nodoc


class CoreEvent_AudioDevicesReset extends CoreEvent {
  const CoreEvent_AudioDevicesReset({required this.input, required this.output}): super._();
  

 final  bool input;
 final  bool output;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_AudioDevicesResetCopyWith<CoreEvent_AudioDevicesReset> get copyWith => _$CoreEvent_AudioDevicesResetCopyWithImpl<CoreEvent_AudioDevicesReset>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_AudioDevicesReset&&(identical(other.input, input) || other.input == input)&&(identical(other.output, output) || other.output == output));
}


@override
int get hashCode {
    return Object.hash(runtimeType,input,output);
}

@override
String toString() {
    return 'CoreEvent.audioDevicesReset(input: $input, output: $output)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_AudioDevicesResetCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_AudioDevicesResetCopyWith(CoreEvent_AudioDevicesReset value, $Res Function(CoreEvent_AudioDevicesReset) _then) = _$CoreEvent_AudioDevicesResetCopyWithImpl;
@useResult
$Res call({
 bool input, bool output
});




}
/// @nodoc
class _$CoreEvent_AudioDevicesResetCopyWithImpl<$Res>
    implements $CoreEvent_AudioDevicesResetCopyWith<$Res> {
  _$CoreEvent_AudioDevicesResetCopyWithImpl(this._self, this._then);

  final CoreEvent_AudioDevicesReset _self;
  final $Res Function(CoreEvent_AudioDevicesReset) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? input = null,Object? output = null,}) {
  return _then(CoreEvent_AudioDevicesReset(
input: null == input ? _self.input : input // ignore: cast_nullable_to_non_nullable
as bool,output: null == output ? _self.output : output // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class CoreEvent_AudioDevicesChanged extends CoreEvent {
  const CoreEvent_AudioDevicesChanged(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_AudioDevicesChanged);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreEvent.audioDevicesChanged()';
}


}




/// @nodoc


class CoreEvent_Speaking extends CoreEvent {
  const CoreEvent_Speaking({required this.clientIds}): super._();
  

 final  Int32List clientIds;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_SpeakingCopyWith<CoreEvent_Speaking> get copyWith => _$CoreEvent_SpeakingCopyWithImpl<CoreEvent_Speaking>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Speaking&&const DeepCollectionEquality().equals(other.clientIds, clientIds));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(clientIds));
}

@override
String toString() {
    return 'CoreEvent.speaking(clientIds: $clientIds)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_SpeakingCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_SpeakingCopyWith(CoreEvent_Speaking value, $Res Function(CoreEvent_Speaking) _then) = _$CoreEvent_SpeakingCopyWithImpl;
@useResult
$Res call({
 Int32List clientIds
});




}
/// @nodoc
class _$CoreEvent_SpeakingCopyWithImpl<$Res>
    implements $CoreEvent_SpeakingCopyWith<$Res> {
  _$CoreEvent_SpeakingCopyWithImpl(this._self, this._then);

  final CoreEvent_Speaking _self;
  final $Res Function(CoreEvent_Speaking) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? clientIds = null,}) {
  return _then(CoreEvent_Speaking(
clientIds: null == clientIds ? _self.clientIds : clientIds // ignore: cast_nullable_to_non_nullable
as Int32List,
  ));
}


}

/// @nodoc


class CoreEvent_SelfSpeaking extends CoreEvent {
  const CoreEvent_SelfSpeaking({required this.speaking}): super._();
  

 final  bool speaking;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_SelfSpeakingCopyWith<CoreEvent_SelfSpeaking> get copyWith => _$CoreEvent_SelfSpeakingCopyWithImpl<CoreEvent_SelfSpeaking>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_SelfSpeaking&&(identical(other.speaking, speaking) || other.speaking == speaking));
}


@override
int get hashCode {
    return Object.hash(runtimeType,speaking);
}

@override
String toString() {
    return 'CoreEvent.selfSpeaking(speaking: $speaking)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_SelfSpeakingCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_SelfSpeakingCopyWith(CoreEvent_SelfSpeaking value, $Res Function(CoreEvent_SelfSpeaking) _then) = _$CoreEvent_SelfSpeakingCopyWithImpl;
@useResult
$Res call({
 bool speaking
});




}
/// @nodoc
class _$CoreEvent_SelfSpeakingCopyWithImpl<$Res>
    implements $CoreEvent_SelfSpeakingCopyWith<$Res> {
  _$CoreEvent_SelfSpeakingCopyWithImpl(this._self, this._then);

  final CoreEvent_SelfSpeaking _self;
  final $Res Function(CoreEvent_SelfSpeaking) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? speaking = null,}) {
  return _then(CoreEvent_SelfSpeaking(
speaking: null == speaking ? _self.speaking : speaking // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class CoreEvent_Levels extends CoreEvent {
  const CoreEvent_Levels({required this.mic, required this.received}): super._();
  

 final  double mic;
 final  double received;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_LevelsCopyWith<CoreEvent_Levels> get copyWith => _$CoreEvent_LevelsCopyWithImpl<CoreEvent_Levels>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Levels&&(identical(other.mic, mic) || other.mic == mic)&&(identical(other.received, received) || other.received == received));
}


@override
int get hashCode {
    return Object.hash(runtimeType,mic,received);
}

@override
String toString() {
    return 'CoreEvent.levels(mic: $mic, received: $received)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_LevelsCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_LevelsCopyWith(CoreEvent_Levels value, $Res Function(CoreEvent_Levels) _then) = _$CoreEvent_LevelsCopyWithImpl;
@useResult
$Res call({
 double mic, double received
});




}
/// @nodoc
class _$CoreEvent_LevelsCopyWithImpl<$Res>
    implements $CoreEvent_LevelsCopyWith<$Res> {
  _$CoreEvent_LevelsCopyWithImpl(this._self, this._then);

  final CoreEvent_Levels _self;
  final $Res Function(CoreEvent_Levels) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? mic = null,Object? received = null,}) {
  return _then(CoreEvent_Levels(
mic: null == mic ? _self.mic : mic // ignore: cast_nullable_to_non_nullable
as double,received: null == received ? _self.received : received // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class CoreEvent_IdentityUpgrade extends CoreEvent {
  const CoreEvent_IdentityUpgrade({required this.identityId, required this.from, required this.to}): super._();
  

 final  String identityId;
 final  int from;
 final  int to;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_IdentityUpgradeCopyWith<CoreEvent_IdentityUpgrade> get copyWith => _$CoreEvent_IdentityUpgradeCopyWithImpl<CoreEvent_IdentityUpgrade>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_IdentityUpgrade&&(identical(other.identityId, identityId) || other.identityId == identityId)&&(identical(other.from, from) || other.from == from)&&(identical(other.to, to) || other.to == to));
}


@override
int get hashCode {
    return Object.hash(runtimeType,identityId,from,to);
}

@override
String toString() {
    return 'CoreEvent.identityUpgrade(identityId: $identityId, from: $from, to: $to)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_IdentityUpgradeCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_IdentityUpgradeCopyWith(CoreEvent_IdentityUpgrade value, $Res Function(CoreEvent_IdentityUpgrade) _then) = _$CoreEvent_IdentityUpgradeCopyWithImpl;
@useResult
$Res call({
 String identityId, int from, int to
});




}
/// @nodoc
class _$CoreEvent_IdentityUpgradeCopyWithImpl<$Res>
    implements $CoreEvent_IdentityUpgradeCopyWith<$Res> {
  _$CoreEvent_IdentityUpgradeCopyWithImpl(this._self, this._then);

  final CoreEvent_IdentityUpgrade _self;
  final $Res Function(CoreEvent_IdentityUpgrade) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? identityId = null,Object? from = null,Object? to = null,}) {
  return _then(CoreEvent_IdentityUpgrade(
identityId: null == identityId ? _self.identityId : identityId // ignore: cast_nullable_to_non_nullable
as String,from: null == from ? _self.from : from // ignore: cast_nullable_to_non_nullable
as int,to: null == to ? _self.to : to // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_IdentityUpgraded extends CoreEvent {
  const CoreEvent_IdentityUpgraded({required this.identityId, required this.level}): super._();
  

 final  String identityId;
 final  int level;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_IdentityUpgradedCopyWith<CoreEvent_IdentityUpgraded> get copyWith => _$CoreEvent_IdentityUpgradedCopyWithImpl<CoreEvent_IdentityUpgraded>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_IdentityUpgraded&&(identical(other.identityId, identityId) || other.identityId == identityId)&&(identical(other.level, level) || other.level == level));
}


@override
int get hashCode {
    return Object.hash(runtimeType,identityId,level);
}

@override
String toString() {
    return 'CoreEvent.identityUpgraded(identityId: $identityId, level: $level)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_IdentityUpgradedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_IdentityUpgradedCopyWith(CoreEvent_IdentityUpgraded value, $Res Function(CoreEvent_IdentityUpgraded) _then) = _$CoreEvent_IdentityUpgradedCopyWithImpl;
@useResult
$Res call({
 String identityId, int level
});




}
/// @nodoc
class _$CoreEvent_IdentityUpgradedCopyWithImpl<$Res>
    implements $CoreEvent_IdentityUpgradedCopyWith<$Res> {
  _$CoreEvent_IdentityUpgradedCopyWithImpl(this._self, this._then);

  final CoreEvent_IdentityUpgraded _self;
  final $Res Function(CoreEvent_IdentityUpgraded) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? identityId = null,Object? level = null,}) {
  return _then(CoreEvent_IdentityUpgraded(
identityId: null == identityId ? _self.identityId : identityId // ignore: cast_nullable_to_non_nullable
as String,level: null == level ? _self.level : level // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_TransferStarted extends CoreEvent {
  const CoreEvent_TransferStarted({required this.id, required this.direction, required this.remotePath, required this.total}): super._();
  

 final  int id;
 final  CoreTransferDirection direction;
 final  String remotePath;
 final  int total;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_TransferStartedCopyWith<CoreEvent_TransferStarted> get copyWith => _$CoreEvent_TransferStartedCopyWithImpl<CoreEvent_TransferStarted>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_TransferStarted&&(identical(other.id, id) || other.id == id)&&(identical(other.direction, direction) || other.direction == direction)&&(identical(other.remotePath, remotePath) || other.remotePath == remotePath)&&(identical(other.total, total) || other.total == total));
}


@override
int get hashCode {
    return Object.hash(runtimeType,id,direction,remotePath,total);
}

@override
String toString() {
    return 'CoreEvent.transferStarted(id: $id, direction: $direction, remotePath: $remotePath, total: $total)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_TransferStartedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_TransferStartedCopyWith(CoreEvent_TransferStarted value, $Res Function(CoreEvent_TransferStarted) _then) = _$CoreEvent_TransferStartedCopyWithImpl;
@useResult
$Res call({
 int id, CoreTransferDirection direction, String remotePath, int total
});




}
/// @nodoc
class _$CoreEvent_TransferStartedCopyWithImpl<$Res>
    implements $CoreEvent_TransferStartedCopyWith<$Res> {
  _$CoreEvent_TransferStartedCopyWithImpl(this._self, this._then);

  final CoreEvent_TransferStarted _self;
  final $Res Function(CoreEvent_TransferStarted) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,Object? direction = null,Object? remotePath = null,Object? total = null,}) {
  return _then(CoreEvent_TransferStarted(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,direction: null == direction ? _self.direction : direction // ignore: cast_nullable_to_non_nullable
as CoreTransferDirection,remotePath: null == remotePath ? _self.remotePath : remotePath // ignore: cast_nullable_to_non_nullable
as String,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_TransferProgress extends CoreEvent {
  const CoreEvent_TransferProgress({required this.id, required this.transferred, required this.total}): super._();
  

 final  int id;
 final  int transferred;
 final  int total;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_TransferProgressCopyWith<CoreEvent_TransferProgress> get copyWith => _$CoreEvent_TransferProgressCopyWithImpl<CoreEvent_TransferProgress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_TransferProgress&&(identical(other.id, id) || other.id == id)&&(identical(other.transferred, transferred) || other.transferred == transferred)&&(identical(other.total, total) || other.total == total));
}


@override
int get hashCode {
    return Object.hash(runtimeType,id,transferred,total);
}

@override
String toString() {
    return 'CoreEvent.transferProgress(id: $id, transferred: $transferred, total: $total)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_TransferProgressCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_TransferProgressCopyWith(CoreEvent_TransferProgress value, $Res Function(CoreEvent_TransferProgress) _then) = _$CoreEvent_TransferProgressCopyWithImpl;
@useResult
$Res call({
 int id, int transferred, int total
});




}
/// @nodoc
class _$CoreEvent_TransferProgressCopyWithImpl<$Res>
    implements $CoreEvent_TransferProgressCopyWith<$Res> {
  _$CoreEvent_TransferProgressCopyWithImpl(this._self, this._then);

  final CoreEvent_TransferProgress _self;
  final $Res Function(CoreEvent_TransferProgress) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,Object? transferred = null,Object? total = null,}) {
  return _then(CoreEvent_TransferProgress(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,transferred: null == transferred ? _self.transferred : transferred // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_TransferFinished extends CoreEvent {
  const CoreEvent_TransferFinished({required this.id, this.error, this.cancelled = false}): super._();
  

 final  int id;
 final  String? error;
@JsonKey() final  bool cancelled;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_TransferFinishedCopyWith<CoreEvent_TransferFinished> get copyWith => _$CoreEvent_TransferFinishedCopyWithImpl<CoreEvent_TransferFinished>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_TransferFinished&&(identical(other.id, id) || other.id == id)&&(identical(other.error, error) || other.error == error)&&(identical(other.cancelled, cancelled) || other.cancelled == cancelled));
}


@override
int get hashCode {
    return Object.hash(runtimeType,id,error,cancelled);
}

@override
String toString() {
    return 'CoreEvent.transferFinished(id: $id, error: $error, cancelled: $cancelled)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_TransferFinishedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_TransferFinishedCopyWith(CoreEvent_TransferFinished value, $Res Function(CoreEvent_TransferFinished) _then) = _$CoreEvent_TransferFinishedCopyWithImpl;
@useResult
$Res call({
 int id, String? error, bool cancelled
});




}
/// @nodoc
class _$CoreEvent_TransferFinishedCopyWithImpl<$Res>
    implements $CoreEvent_TransferFinishedCopyWith<$Res> {
  _$CoreEvent_TransferFinishedCopyWithImpl(this._self, this._then);

  final CoreEvent_TransferFinished _self;
  final $Res Function(CoreEvent_TransferFinished) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,Object? error = freezed,Object? cancelled = null,}) {
  return _then(CoreEvent_TransferFinished(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,error: freezed == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String?,cancelled: null == cancelled ? _self.cancelled : cancelled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class CoreEvent_Streams extends CoreEvent {
  const CoreEvent_Streams({required  List<StreamView> streams, this.watching}): _streams = streams,super._();
  

 final  List<StreamView> _streams;
 List<StreamView> get streams {
  if (_streams is EqualUnmodifiableListView) return _streams;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_streams);
}

 final  String? watching;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_StreamsCopyWith<CoreEvent_Streams> get copyWith => _$CoreEvent_StreamsCopyWithImpl<CoreEvent_Streams>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Streams&&const DeepCollectionEquality().equals(other.streams, _streams)&&(identical(other.watching, watching) || other.watching == watching));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_streams),watching);
}

@override
String toString() {
    return 'CoreEvent.streams(streams: $streams, watching: $watching)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_StreamsCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_StreamsCopyWith(CoreEvent_Streams value, $Res Function(CoreEvent_Streams) _then) = _$CoreEvent_StreamsCopyWithImpl;
@useResult
$Res call({
 List<StreamView> streams, String? watching
});




}
/// @nodoc
class _$CoreEvent_StreamsCopyWithImpl<$Res>
    implements $CoreEvent_StreamsCopyWith<$Res> {
  _$CoreEvent_StreamsCopyWithImpl(this._self, this._then);

  final CoreEvent_Streams _self;
  final $Res Function(CoreEvent_Streams) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streams = null,Object? watching = freezed,}) {
  return _then(CoreEvent_Streams(
streams: null == streams ? _self._streams : streams // ignore: cast_nullable_to_non_nullable
as List<StreamView>,watching: freezed == watching ? _self.watching : watching // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class CoreEvent_StreamOffer extends CoreEvent {
  const CoreEvent_StreamOffer({required this.streamId, required this.sourceClientId, required this.sdp}): super._();
  

 final  String streamId;
 final  int sourceClientId;
 final  String sdp;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_StreamOfferCopyWith<CoreEvent_StreamOffer> get copyWith => _$CoreEvent_StreamOfferCopyWithImpl<CoreEvent_StreamOffer>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_StreamOffer&&(identical(other.streamId, streamId) || other.streamId == streamId)&&(identical(other.sourceClientId, sourceClientId) || other.sourceClientId == sourceClientId)&&(identical(other.sdp, sdp) || other.sdp == sdp));
}


@override
int get hashCode {
    return Object.hash(runtimeType,streamId,sourceClientId,sdp);
}

@override
String toString() {
    return 'CoreEvent.streamOffer(streamId: $streamId, sourceClientId: $sourceClientId, sdp: $sdp)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_StreamOfferCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_StreamOfferCopyWith(CoreEvent_StreamOffer value, $Res Function(CoreEvent_StreamOffer) _then) = _$CoreEvent_StreamOfferCopyWithImpl;
@useResult
$Res call({
 String streamId, int sourceClientId, String sdp
});




}
/// @nodoc
class _$CoreEvent_StreamOfferCopyWithImpl<$Res>
    implements $CoreEvent_StreamOfferCopyWith<$Res> {
  _$CoreEvent_StreamOfferCopyWithImpl(this._self, this._then);

  final CoreEvent_StreamOffer _self;
  final $Res Function(CoreEvent_StreamOffer) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streamId = null,Object? sourceClientId = null,Object? sdp = null,}) {
  return _then(CoreEvent_StreamOffer(
streamId: null == streamId ? _self.streamId : streamId // ignore: cast_nullable_to_non_nullable
as String,sourceClientId: null == sourceClientId ? _self.sourceClientId : sourceClientId // ignore: cast_nullable_to_non_nullable
as int,sdp: null == sdp ? _self.sdp : sdp // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreEvent_StreamIceCandidate extends CoreEvent {
  const CoreEvent_StreamIceCandidate({required this.streamId, required this.sourceClientId, required this.sdp, this.mid, this.mLine}): super._();
  

 final  String streamId;
 final  int sourceClientId;
 final  String sdp;
 final  String? mid;
 final  int? mLine;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_StreamIceCandidateCopyWith<CoreEvent_StreamIceCandidate> get copyWith => _$CoreEvent_StreamIceCandidateCopyWithImpl<CoreEvent_StreamIceCandidate>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_StreamIceCandidate&&(identical(other.streamId, streamId) || other.streamId == streamId)&&(identical(other.sourceClientId, sourceClientId) || other.sourceClientId == sourceClientId)&&(identical(other.sdp, sdp) || other.sdp == sdp)&&(identical(other.mid, mid) || other.mid == mid)&&(identical(other.mLine, mLine) || other.mLine == mLine));
}


@override
int get hashCode {
    return Object.hash(runtimeType,streamId,sourceClientId,sdp,mid,mLine);
}

@override
String toString() {
    return 'CoreEvent.streamIceCandidate(streamId: $streamId, sourceClientId: $sourceClientId, sdp: $sdp, mid: $mid, mLine: $mLine)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_StreamIceCandidateCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_StreamIceCandidateCopyWith(CoreEvent_StreamIceCandidate value, $Res Function(CoreEvent_StreamIceCandidate) _then) = _$CoreEvent_StreamIceCandidateCopyWithImpl;
@useResult
$Res call({
 String streamId, int sourceClientId, String sdp, String? mid, int? mLine
});




}
/// @nodoc
class _$CoreEvent_StreamIceCandidateCopyWithImpl<$Res>
    implements $CoreEvent_StreamIceCandidateCopyWith<$Res> {
  _$CoreEvent_StreamIceCandidateCopyWithImpl(this._self, this._then);

  final CoreEvent_StreamIceCandidate _self;
  final $Res Function(CoreEvent_StreamIceCandidate) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streamId = null,Object? sourceClientId = null,Object? sdp = null,Object? mid = freezed,Object? mLine = freezed,}) {
  return _then(CoreEvent_StreamIceCandidate(
streamId: null == streamId ? _self.streamId : streamId // ignore: cast_nullable_to_non_nullable
as String,sourceClientId: null == sourceClientId ? _self.sourceClientId : sourceClientId // ignore: cast_nullable_to_non_nullable
as int,sdp: null == sdp ? _self.sdp : sdp // ignore: cast_nullable_to_non_nullable
as String,mid: freezed == mid ? _self.mid : mid // ignore: cast_nullable_to_non_nullable
as String?,mLine: freezed == mLine ? _self.mLine : mLine // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class CoreEvent_StreamEnded extends CoreEvent {
  const CoreEvent_StreamEnded({required this.streamId, required this.reason}): super._();
  

 final  String streamId;
 final  StreamEndReason reason;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_StreamEndedCopyWith<CoreEvent_StreamEnded> get copyWith => _$CoreEvent_StreamEndedCopyWithImpl<CoreEvent_StreamEnded>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_StreamEnded&&(identical(other.streamId, streamId) || other.streamId == streamId)&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode {
    return Object.hash(runtimeType,streamId,reason);
}

@override
String toString() {
    return 'CoreEvent.streamEnded(streamId: $streamId, reason: $reason)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_StreamEndedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_StreamEndedCopyWith(CoreEvent_StreamEnded value, $Res Function(CoreEvent_StreamEnded) _then) = _$CoreEvent_StreamEndedCopyWithImpl;
@useResult
$Res call({
 String streamId, StreamEndReason reason
});




}
/// @nodoc
class _$CoreEvent_StreamEndedCopyWithImpl<$Res>
    implements $CoreEvent_StreamEndedCopyWith<$Res> {
  _$CoreEvent_StreamEndedCopyWithImpl(this._self, this._then);

  final CoreEvent_StreamEnded _self;
  final $Res Function(CoreEvent_StreamEnded) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streamId = null,Object? reason = null,}) {
  return _then(CoreEvent_StreamEnded(
streamId: null == streamId ? _self.streamId : streamId // ignore: cast_nullable_to_non_nullable
as String,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as StreamEndReason,
  ));
}


}

/// @nodoc


class CoreEvent_ScreenSharePublished extends CoreEvent {
  const CoreEvent_ScreenSharePublished({required this.streamId}): super._();
  

 final  String streamId;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ScreenSharePublishedCopyWith<CoreEvent_ScreenSharePublished> get copyWith => _$CoreEvent_ScreenSharePublishedCopyWithImpl<CoreEvent_ScreenSharePublished>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ScreenSharePublished&&(identical(other.streamId, streamId) || other.streamId == streamId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,streamId);
}

@override
String toString() {
    return 'CoreEvent.screenSharePublished(streamId: $streamId)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ScreenSharePublishedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ScreenSharePublishedCopyWith(CoreEvent_ScreenSharePublished value, $Res Function(CoreEvent_ScreenSharePublished) _then) = _$CoreEvent_ScreenSharePublishedCopyWithImpl;
@useResult
$Res call({
 String streamId
});




}
/// @nodoc
class _$CoreEvent_ScreenSharePublishedCopyWithImpl<$Res>
    implements $CoreEvent_ScreenSharePublishedCopyWith<$Res> {
  _$CoreEvent_ScreenSharePublishedCopyWithImpl(this._self, this._then);

  final CoreEvent_ScreenSharePublished _self;
  final $Res Function(CoreEvent_ScreenSharePublished) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streamId = null,}) {
  return _then(CoreEvent_ScreenSharePublished(
streamId: null == streamId ? _self.streamId : streamId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreEvent_ScreenShareStopped extends CoreEvent {
  const CoreEvent_ScreenShareStopped(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ScreenShareStopped);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreEvent.screenShareStopped()';
}


}




/// @nodoc


class CoreEvent_StreamViewerJoinRequested extends CoreEvent {
  const CoreEvent_StreamViewerJoinRequested({required this.streamId, required this.viewerClid}): super._();
  

 final  String streamId;
 final  int viewerClid;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_StreamViewerJoinRequestedCopyWith<CoreEvent_StreamViewerJoinRequested> get copyWith => _$CoreEvent_StreamViewerJoinRequestedCopyWithImpl<CoreEvent_StreamViewerJoinRequested>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_StreamViewerJoinRequested&&(identical(other.streamId, streamId) || other.streamId == streamId)&&(identical(other.viewerClid, viewerClid) || other.viewerClid == viewerClid));
}


@override
int get hashCode {
    return Object.hash(runtimeType,streamId,viewerClid);
}

@override
String toString() {
    return 'CoreEvent.streamViewerJoinRequested(streamId: $streamId, viewerClid: $viewerClid)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_StreamViewerJoinRequestedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_StreamViewerJoinRequestedCopyWith(CoreEvent_StreamViewerJoinRequested value, $Res Function(CoreEvent_StreamViewerJoinRequested) _then) = _$CoreEvent_StreamViewerJoinRequestedCopyWithImpl;
@useResult
$Res call({
 String streamId, int viewerClid
});




}
/// @nodoc
class _$CoreEvent_StreamViewerJoinRequestedCopyWithImpl<$Res>
    implements $CoreEvent_StreamViewerJoinRequestedCopyWith<$Res> {
  _$CoreEvent_StreamViewerJoinRequestedCopyWithImpl(this._self, this._then);

  final CoreEvent_StreamViewerJoinRequested _self;
  final $Res Function(CoreEvent_StreamViewerJoinRequested) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streamId = null,Object? viewerClid = null,}) {
  return _then(CoreEvent_StreamViewerJoinRequested(
streamId: null == streamId ? _self.streamId : streamId // ignore: cast_nullable_to_non_nullable
as String,viewerClid: null == viewerClid ? _self.viewerClid : viewerClid // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_PublisherSignalReceived extends CoreEvent {
  const CoreEvent_PublisherSignalReceived({required this.streamId, required this.viewerClid, required this.signal}): super._();
  

 final  String streamId;
 final  int viewerClid;
 final  PublisherSignal signal;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_PublisherSignalReceivedCopyWith<CoreEvent_PublisherSignalReceived> get copyWith => _$CoreEvent_PublisherSignalReceivedCopyWithImpl<CoreEvent_PublisherSignalReceived>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_PublisherSignalReceived&&(identical(other.streamId, streamId) || other.streamId == streamId)&&(identical(other.viewerClid, viewerClid) || other.viewerClid == viewerClid)&&(identical(other.signal, signal) || other.signal == signal));
}


@override
int get hashCode {
    return Object.hash(runtimeType,streamId,viewerClid,signal);
}

@override
String toString() {
    return 'CoreEvent.publisherSignalReceived(streamId: $streamId, viewerClid: $viewerClid, signal: $signal)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_PublisherSignalReceivedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_PublisherSignalReceivedCopyWith(CoreEvent_PublisherSignalReceived value, $Res Function(CoreEvent_PublisherSignalReceived) _then) = _$CoreEvent_PublisherSignalReceivedCopyWithImpl;
@useResult
$Res call({
 String streamId, int viewerClid, PublisherSignal signal
});


$PublisherSignalCopyWith<$Res> get signal;

}
/// @nodoc
class _$CoreEvent_PublisherSignalReceivedCopyWithImpl<$Res>
    implements $CoreEvent_PublisherSignalReceivedCopyWith<$Res> {
  _$CoreEvent_PublisherSignalReceivedCopyWithImpl(this._self, this._then);

  final CoreEvent_PublisherSignalReceived _self;
  final $Res Function(CoreEvent_PublisherSignalReceived) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streamId = null,Object? viewerClid = null,Object? signal = null,}) {
  return _then(CoreEvent_PublisherSignalReceived(
streamId: null == streamId ? _self.streamId : streamId // ignore: cast_nullable_to_non_nullable
as String,viewerClid: null == viewerClid ? _self.viewerClid : viewerClid // ignore: cast_nullable_to_non_nullable
as int,signal: null == signal ? _self.signal : signal // ignore: cast_nullable_to_non_nullable
as PublisherSignal,
  ));
}

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$PublisherSignalCopyWith<$Res> get signal {
  
  return $PublisherSignalCopyWith<$Res>(_self.signal, (value) {
    return _then(_self.copyWith(signal: value));
  });
}
}

/// @nodoc


class CoreEvent_StreamViewerLeft extends CoreEvent {
  const CoreEvent_StreamViewerLeft({required this.streamId, required this.viewerClid}): super._();
  

 final  String streamId;
 final  int viewerClid;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_StreamViewerLeftCopyWith<CoreEvent_StreamViewerLeft> get copyWith => _$CoreEvent_StreamViewerLeftCopyWithImpl<CoreEvent_StreamViewerLeft>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_StreamViewerLeft&&(identical(other.streamId, streamId) || other.streamId == streamId)&&(identical(other.viewerClid, viewerClid) || other.viewerClid == viewerClid));
}


@override
int get hashCode {
    return Object.hash(runtimeType,streamId,viewerClid);
}

@override
String toString() {
    return 'CoreEvent.streamViewerLeft(streamId: $streamId, viewerClid: $viewerClid)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_StreamViewerLeftCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_StreamViewerLeftCopyWith(CoreEvent_StreamViewerLeft value, $Res Function(CoreEvent_StreamViewerLeft) _then) = _$CoreEvent_StreamViewerLeftCopyWithImpl;
@useResult
$Res call({
 String streamId, int viewerClid
});




}
/// @nodoc
class _$CoreEvent_StreamViewerLeftCopyWithImpl<$Res>
    implements $CoreEvent_StreamViewerLeftCopyWith<$Res> {
  _$CoreEvent_StreamViewerLeftCopyWithImpl(this._self, this._then);

  final CoreEvent_StreamViewerLeft _self;
  final $Res Function(CoreEvent_StreamViewerLeft) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? streamId = null,Object? viewerClid = null,}) {
  return _then(CoreEvent_StreamViewerLeft(
streamId: null == streamId ? _self.streamId : streamId // ignore: cast_nullable_to_non_nullable
as String,viewerClid: null == viewerClid ? _self.viewerClid : viewerClid // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class CoreEvent_Log extends CoreEvent {
  const CoreEvent_Log({required this.level, required this.message}): super._();
  

 final  String level;
 final  String message;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_LogCopyWith<CoreEvent_Log> get copyWith => _$CoreEvent_LogCopyWithImpl<CoreEvent_Log>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Log&&(identical(other.level, level) || other.level == level)&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,level,message);
}

@override
String toString() {
    return 'CoreEvent.log(level: $level, message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_LogCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_LogCopyWith(CoreEvent_Log value, $Res Function(CoreEvent_Log) _then) = _$CoreEvent_LogCopyWithImpl;
@useResult
$Res call({
 String level, String message
});




}
/// @nodoc
class _$CoreEvent_LogCopyWithImpl<$Res>
    implements $CoreEvent_LogCopyWith<$Res> {
  _$CoreEvent_LogCopyWithImpl(this._self, this._then);

  final CoreEvent_Log _self;
  final $Res Function(CoreEvent_Log) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? level = null,Object? message = null,}) {
  return _then(CoreEvent_Log(
level: null == level ? _self.level : level // ignore: cast_nullable_to_non_nullable
as String,message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreEvent_Denied extends CoreEvent {
  const CoreEvent_Denied({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_DeniedCopyWith<CoreEvent_Denied> get copyWith => _$CoreEvent_DeniedCopyWithImpl<CoreEvent_Denied>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Denied&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreEvent.denied(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_DeniedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_DeniedCopyWith(CoreEvent_Denied value, $Res Function(CoreEvent_Denied) _then) = _$CoreEvent_DeniedCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreEvent_DeniedCopyWithImpl<$Res>
    implements $CoreEvent_DeniedCopyWith<$Res> {
  _$CoreEvent_DeniedCopyWithImpl(this._self, this._then);

  final CoreEvent_Denied _self;
  final $Res Function(CoreEvent_Denied) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreEvent_Denied(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class CoreEvent_Failed extends CoreEvent {
  const CoreEvent_Failed({required this.message}): super._();
  

 final  String message;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_FailedCopyWith<CoreEvent_Failed> get copyWith => _$CoreEvent_FailedCopyWithImpl<CoreEvent_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Failed&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,message);
}

@override
String toString() {
    return 'CoreEvent.failed(message: $message)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_FailedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_FailedCopyWith(CoreEvent_Failed value, $Res Function(CoreEvent_Failed) _then) = _$CoreEvent_FailedCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$CoreEvent_FailedCopyWithImpl<$Res>
    implements $CoreEvent_FailedCopyWith<$Res> {
  _$CoreEvent_FailedCopyWithImpl(this._self, this._then);

  final CoreEvent_Failed _self;
  final $Res Function(CoreEvent_Failed) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(CoreEvent_Failed(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$CoreImageTransferEvent {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreImageTransferEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreImageTransferEvent()';
}


}

/// @nodoc
class $CoreImageTransferEventCopyWith<$Res>  {
$CoreImageTransferEventCopyWith(CoreImageTransferEvent _, $Res Function(CoreImageTransferEvent) __);
}


/// Adds pattern-matching-related methods to [CoreImageTransferEvent].
extension CoreImageTransferEventPatterns on CoreImageTransferEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( CoreImageTransferEvent_Progress value)?  progress,TResult Function( CoreImageTransferEvent_Uploaded value)?  uploaded,TResult Function( CoreImageTransferEvent_Downloaded value)?  downloaded,TResult Function( CoreImageTransferEvent_Failed value)?  failed,required TResult orElse(),}){
final _that = this;
switch (_that) {
case CoreImageTransferEvent_Progress() when progress != null:
return progress(_that);case CoreImageTransferEvent_Uploaded() when uploaded != null:
return uploaded(_that);case CoreImageTransferEvent_Downloaded() when downloaded != null:
return downloaded(_that);case CoreImageTransferEvent_Failed() when failed != null:
return failed(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( CoreImageTransferEvent_Progress value)  progress,required TResult Function( CoreImageTransferEvent_Uploaded value)  uploaded,required TResult Function( CoreImageTransferEvent_Downloaded value)  downloaded,required TResult Function( CoreImageTransferEvent_Failed value)  failed,}){
final _that = this;
switch (_that) {
case CoreImageTransferEvent_Progress():
return progress(_that);case CoreImageTransferEvent_Uploaded():
return uploaded(_that);case CoreImageTransferEvent_Downloaded():
return downloaded(_that);case CoreImageTransferEvent_Failed():
return failed(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( CoreImageTransferEvent_Progress value)?  progress,TResult? Function( CoreImageTransferEvent_Uploaded value)?  uploaded,TResult? Function( CoreImageTransferEvent_Downloaded value)?  downloaded,TResult? Function( CoreImageTransferEvent_Failed value)?  failed,}){
final _that = this;
switch (_that) {
case CoreImageTransferEvent_Progress() when progress != null:
return progress(_that);case CoreImageTransferEvent_Uploaded() when uploaded != null:
return uploaded(_that);case CoreImageTransferEvent_Downloaded() when downloaded != null:
return downloaded(_that);case CoreImageTransferEvent_Failed() when failed != null:
return failed(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( int transferred,  int? total)?  progress,TResult Function( String url,  CloudUploadQuotaView? cloudQuota)?  uploaded,TResult Function( Uint8List bytes)?  downloaded,TResult Function( CoreError error)?  failed,required TResult orElse(),}) {final _that = this;
switch (_that) {
case CoreImageTransferEvent_Progress() when progress != null:
return progress(_that.transferred,_that.total);case CoreImageTransferEvent_Uploaded() when uploaded != null:
return uploaded(_that.url,_that.cloudQuota);case CoreImageTransferEvent_Downloaded() when downloaded != null:
return downloaded(_that.bytes);case CoreImageTransferEvent_Failed() when failed != null:
return failed(_that.error);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( int transferred,  int? total)  progress,required TResult Function( String url,  CloudUploadQuotaView? cloudQuota)  uploaded,required TResult Function( Uint8List bytes)  downloaded,required TResult Function( CoreError error)  failed,}) {final _that = this;
switch (_that) {
case CoreImageTransferEvent_Progress():
return progress(_that.transferred,_that.total);case CoreImageTransferEvent_Uploaded():
return uploaded(_that.url,_that.cloudQuota);case CoreImageTransferEvent_Downloaded():
return downloaded(_that.bytes);case CoreImageTransferEvent_Failed():
return failed(_that.error);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( int transferred,  int? total)?  progress,TResult? Function( String url,  CloudUploadQuotaView? cloudQuota)?  uploaded,TResult? Function( Uint8List bytes)?  downloaded,TResult? Function( CoreError error)?  failed,}) {final _that = this;
switch (_that) {
case CoreImageTransferEvent_Progress() when progress != null:
return progress(_that.transferred,_that.total);case CoreImageTransferEvent_Uploaded() when uploaded != null:
return uploaded(_that.url,_that.cloudQuota);case CoreImageTransferEvent_Downloaded() when downloaded != null:
return downloaded(_that.bytes);case CoreImageTransferEvent_Failed() when failed != null:
return failed(_that.error);case _:
  return null;

}
}

}

/// @nodoc


class CoreImageTransferEvent_Progress extends CoreImageTransferEvent {
  const CoreImageTransferEvent_Progress({required this.transferred, this.total}): super._();
  

 final  int transferred;
 final  int? total;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreImageTransferEvent_ProgressCopyWith<CoreImageTransferEvent_Progress> get copyWith => _$CoreImageTransferEvent_ProgressCopyWithImpl<CoreImageTransferEvent_Progress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreImageTransferEvent_Progress&&(identical(other.transferred, transferred) || other.transferred == transferred)&&(identical(other.total, total) || other.total == total));
}


@override
int get hashCode {
    return Object.hash(runtimeType,transferred,total);
}

@override
String toString() {
    return 'CoreImageTransferEvent.progress(transferred: $transferred, total: $total)';
}


}

/// @nodoc
abstract mixin class $CoreImageTransferEvent_ProgressCopyWith<$Res> implements $CoreImageTransferEventCopyWith<$Res> {
  factory $CoreImageTransferEvent_ProgressCopyWith(CoreImageTransferEvent_Progress value, $Res Function(CoreImageTransferEvent_Progress) _then) = _$CoreImageTransferEvent_ProgressCopyWithImpl;
@useResult
$Res call({
 int transferred, int? total
});




}
/// @nodoc
class _$CoreImageTransferEvent_ProgressCopyWithImpl<$Res>
    implements $CoreImageTransferEvent_ProgressCopyWith<$Res> {
  _$CoreImageTransferEvent_ProgressCopyWithImpl(this._self, this._then);

  final CoreImageTransferEvent_Progress _self;
  final $Res Function(CoreImageTransferEvent_Progress) _then;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? transferred = null,Object? total = freezed,}) {
  return _then(CoreImageTransferEvent_Progress(
transferred: null == transferred ? _self.transferred : transferred // ignore: cast_nullable_to_non_nullable
as int,total: freezed == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class CoreImageTransferEvent_Uploaded extends CoreImageTransferEvent {
  const CoreImageTransferEvent_Uploaded({required this.url, this.cloudQuota}): super._();
  

 final  String url;
 final  CloudUploadQuotaView? cloudQuota;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreImageTransferEvent_UploadedCopyWith<CoreImageTransferEvent_Uploaded> get copyWith => _$CoreImageTransferEvent_UploadedCopyWithImpl<CoreImageTransferEvent_Uploaded>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreImageTransferEvent_Uploaded&&(identical(other.url, url) || other.url == url)&&(identical(other.cloudQuota, cloudQuota) || other.cloudQuota == cloudQuota));
}


@override
int get hashCode {
    return Object.hash(runtimeType,url,cloudQuota);
}

@override
String toString() {
    return 'CoreImageTransferEvent.uploaded(url: $url, cloudQuota: $cloudQuota)';
}


}

/// @nodoc
abstract mixin class $CoreImageTransferEvent_UploadedCopyWith<$Res> implements $CoreImageTransferEventCopyWith<$Res> {
  factory $CoreImageTransferEvent_UploadedCopyWith(CoreImageTransferEvent_Uploaded value, $Res Function(CoreImageTransferEvent_Uploaded) _then) = _$CoreImageTransferEvent_UploadedCopyWithImpl;
@useResult
$Res call({
 String url, CloudUploadQuotaView? cloudQuota
});




}
/// @nodoc
class _$CoreImageTransferEvent_UploadedCopyWithImpl<$Res>
    implements $CoreImageTransferEvent_UploadedCopyWith<$Res> {
  _$CoreImageTransferEvent_UploadedCopyWithImpl(this._self, this._then);

  final CoreImageTransferEvent_Uploaded _self;
  final $Res Function(CoreImageTransferEvent_Uploaded) _then;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? url = null,Object? cloudQuota = freezed,}) {
  return _then(CoreImageTransferEvent_Uploaded(
url: null == url ? _self.url : url // ignore: cast_nullable_to_non_nullable
as String,cloudQuota: freezed == cloudQuota ? _self.cloudQuota : cloudQuota // ignore: cast_nullable_to_non_nullable
as CloudUploadQuotaView?,
  ));
}


}

/// @nodoc


class CoreImageTransferEvent_Downloaded extends CoreImageTransferEvent {
  const CoreImageTransferEvent_Downloaded({required this.bytes}): super._();
  

 final  Uint8List bytes;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreImageTransferEvent_DownloadedCopyWith<CoreImageTransferEvent_Downloaded> get copyWith => _$CoreImageTransferEvent_DownloadedCopyWithImpl<CoreImageTransferEvent_Downloaded>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreImageTransferEvent_Downloaded&&const DeepCollectionEquality().equals(other.bytes, bytes));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(bytes));
}

@override
String toString() {
    return 'CoreImageTransferEvent.downloaded(bytes: $bytes)';
}


}

/// @nodoc
abstract mixin class $CoreImageTransferEvent_DownloadedCopyWith<$Res> implements $CoreImageTransferEventCopyWith<$Res> {
  factory $CoreImageTransferEvent_DownloadedCopyWith(CoreImageTransferEvent_Downloaded value, $Res Function(CoreImageTransferEvent_Downloaded) _then) = _$CoreImageTransferEvent_DownloadedCopyWithImpl;
@useResult
$Res call({
 Uint8List bytes
});




}
/// @nodoc
class _$CoreImageTransferEvent_DownloadedCopyWithImpl<$Res>
    implements $CoreImageTransferEvent_DownloadedCopyWith<$Res> {
  _$CoreImageTransferEvent_DownloadedCopyWithImpl(this._self, this._then);

  final CoreImageTransferEvent_Downloaded _self;
  final $Res Function(CoreImageTransferEvent_Downloaded) _then;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? bytes = null,}) {
  return _then(CoreImageTransferEvent_Downloaded(
bytes: null == bytes ? _self.bytes : bytes // ignore: cast_nullable_to_non_nullable
as Uint8List,
  ));
}


}

/// @nodoc


class CoreImageTransferEvent_Failed extends CoreImageTransferEvent {
  const CoreImageTransferEvent_Failed({required this.error}): super._();
  

 final  CoreError error;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreImageTransferEvent_FailedCopyWith<CoreImageTransferEvent_Failed> get copyWith => _$CoreImageTransferEvent_FailedCopyWithImpl<CoreImageTransferEvent_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreImageTransferEvent_Failed&&(identical(other.error, error) || other.error == error));
}


@override
int get hashCode {
    return Object.hash(runtimeType,error);
}

@override
String toString() {
    return 'CoreImageTransferEvent.failed(error: $error)';
}


}

/// @nodoc
abstract mixin class $CoreImageTransferEvent_FailedCopyWith<$Res> implements $CoreImageTransferEventCopyWith<$Res> {
  factory $CoreImageTransferEvent_FailedCopyWith(CoreImageTransferEvent_Failed value, $Res Function(CoreImageTransferEvent_Failed) _then) = _$CoreImageTransferEvent_FailedCopyWithImpl;
@useResult
$Res call({
 CoreError error
});


$CoreErrorCopyWith<$Res> get error;

}
/// @nodoc
class _$CoreImageTransferEvent_FailedCopyWithImpl<$Res>
    implements $CoreImageTransferEvent_FailedCopyWith<$Res> {
  _$CoreImageTransferEvent_FailedCopyWithImpl(this._self, this._then);

  final CoreImageTransferEvent_Failed _self;
  final $Res Function(CoreImageTransferEvent_Failed) _then;

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? error = null,}) {
  return _then(CoreImageTransferEvent_Failed(
error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as CoreError,
  ));
}

/// Create a copy of CoreImageTransferEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$CoreErrorCopyWith<$Res> get error {
  
  return $CoreErrorCopyWith<$Res>(_self.error, (value) {
    return _then(_self.copyWith(error: value));
  });
}
}

/// @nodoc
mixin _$CoreSessionState {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreSessionState);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreSessionState()';
}


}

/// @nodoc
class $CoreSessionStateCopyWith<$Res>  {
$CoreSessionStateCopyWith(CoreSessionState _, $Res Function(CoreSessionState) __);
}


/// Adds pattern-matching-related methods to [CoreSessionState].
extension CoreSessionStatePatterns on CoreSessionState {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( CoreSessionState_Disconnected value)?  disconnected,TResult Function( CoreSessionState_Connecting value)?  connecting,TResult Function( CoreSessionState_Connected value)?  connected,TResult Function( CoreSessionState_Reconnecting value)?  reconnecting,required TResult orElse(),}){
final _that = this;
switch (_that) {
case CoreSessionState_Disconnected() when disconnected != null:
return disconnected(_that);case CoreSessionState_Connecting() when connecting != null:
return connecting(_that);case CoreSessionState_Connected() when connected != null:
return connected(_that);case CoreSessionState_Reconnecting() when reconnecting != null:
return reconnecting(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( CoreSessionState_Disconnected value)  disconnected,required TResult Function( CoreSessionState_Connecting value)  connecting,required TResult Function( CoreSessionState_Connected value)  connected,required TResult Function( CoreSessionState_Reconnecting value)  reconnecting,}){
final _that = this;
switch (_that) {
case CoreSessionState_Disconnected():
return disconnected(_that);case CoreSessionState_Connecting():
return connecting(_that);case CoreSessionState_Connected():
return connected(_that);case CoreSessionState_Reconnecting():
return reconnecting(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( CoreSessionState_Disconnected value)?  disconnected,TResult? Function( CoreSessionState_Connecting value)?  connecting,TResult? Function( CoreSessionState_Connected value)?  connected,TResult? Function( CoreSessionState_Reconnecting value)?  reconnecting,}){
final _that = this;
switch (_that) {
case CoreSessionState_Disconnected() when disconnected != null:
return disconnected(_that);case CoreSessionState_Connecting() when connecting != null:
return connecting(_that);case CoreSessionState_Connected() when connected != null:
return connected(_that);case CoreSessionState_Reconnecting() when reconnecting != null:
return reconnecting(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  disconnected,TResult Function()?  connecting,TResult Function( int clientId,  int channelId,  bool screenShareSupported)?  connected,TResult Function( int attempt,  int delayMs)?  reconnecting,required TResult orElse(),}) {final _that = this;
switch (_that) {
case CoreSessionState_Disconnected() when disconnected != null:
return disconnected();case CoreSessionState_Connecting() when connecting != null:
return connecting();case CoreSessionState_Connected() when connected != null:
return connected(_that.clientId,_that.channelId,_that.screenShareSupported);case CoreSessionState_Reconnecting() when reconnecting != null:
return reconnecting(_that.attempt,_that.delayMs);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  disconnected,required TResult Function()  connecting,required TResult Function( int clientId,  int channelId,  bool screenShareSupported)  connected,required TResult Function( int attempt,  int delayMs)  reconnecting,}) {final _that = this;
switch (_that) {
case CoreSessionState_Disconnected():
return disconnected();case CoreSessionState_Connecting():
return connecting();case CoreSessionState_Connected():
return connected(_that.clientId,_that.channelId,_that.screenShareSupported);case CoreSessionState_Reconnecting():
return reconnecting(_that.attempt,_that.delayMs);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  disconnected,TResult? Function()?  connecting,TResult? Function( int clientId,  int channelId,  bool screenShareSupported)?  connected,TResult? Function( int attempt,  int delayMs)?  reconnecting,}) {final _that = this;
switch (_that) {
case CoreSessionState_Disconnected() when disconnected != null:
return disconnected();case CoreSessionState_Connecting() when connecting != null:
return connecting();case CoreSessionState_Connected() when connected != null:
return connected(_that.clientId,_that.channelId,_that.screenShareSupported);case CoreSessionState_Reconnecting() when reconnecting != null:
return reconnecting(_that.attempt,_that.delayMs);case _:
  return null;

}
}

}

/// @nodoc


class CoreSessionState_Disconnected extends CoreSessionState {
  const CoreSessionState_Disconnected(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreSessionState_Disconnected);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreSessionState.disconnected()';
}


}




/// @nodoc


class CoreSessionState_Connecting extends CoreSessionState {
  const CoreSessionState_Connecting(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreSessionState_Connecting);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'CoreSessionState.connecting()';
}


}




/// @nodoc


class CoreSessionState_Connected extends CoreSessionState {
  const CoreSessionState_Connected({required this.clientId, required this.channelId, this.screenShareSupported = false}): super._();
  

 final  int clientId;
 final  int channelId;
@JsonKey() final  bool screenShareSupported;

/// Create a copy of CoreSessionState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreSessionState_ConnectedCopyWith<CoreSessionState_Connected> get copyWith => _$CoreSessionState_ConnectedCopyWithImpl<CoreSessionState_Connected>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreSessionState_Connected&&(identical(other.clientId, clientId) || other.clientId == clientId)&&(identical(other.channelId, channelId) || other.channelId == channelId)&&(identical(other.screenShareSupported, screenShareSupported) || other.screenShareSupported == screenShareSupported));
}


@override
int get hashCode {
    return Object.hash(runtimeType,clientId,channelId,screenShareSupported);
}

@override
String toString() {
    return 'CoreSessionState.connected(clientId: $clientId, channelId: $channelId, screenShareSupported: $screenShareSupported)';
}


}

/// @nodoc
abstract mixin class $CoreSessionState_ConnectedCopyWith<$Res> implements $CoreSessionStateCopyWith<$Res> {
  factory $CoreSessionState_ConnectedCopyWith(CoreSessionState_Connected value, $Res Function(CoreSessionState_Connected) _then) = _$CoreSessionState_ConnectedCopyWithImpl;
@useResult
$Res call({
 int clientId, int channelId, bool screenShareSupported
});




}
/// @nodoc
class _$CoreSessionState_ConnectedCopyWithImpl<$Res>
    implements $CoreSessionState_ConnectedCopyWith<$Res> {
  _$CoreSessionState_ConnectedCopyWithImpl(this._self, this._then);

  final CoreSessionState_Connected _self;
  final $Res Function(CoreSessionState_Connected) _then;

/// Create a copy of CoreSessionState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? clientId = null,Object? channelId = null,Object? screenShareSupported = null,}) {
  return _then(CoreSessionState_Connected(
clientId: null == clientId ? _self.clientId : clientId // ignore: cast_nullable_to_non_nullable
as int,channelId: null == channelId ? _self.channelId : channelId // ignore: cast_nullable_to_non_nullable
as int,screenShareSupported: null == screenShareSupported ? _self.screenShareSupported : screenShareSupported // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class CoreSessionState_Reconnecting extends CoreSessionState {
  const CoreSessionState_Reconnecting({required this.attempt, required this.delayMs}): super._();
  

 final  int attempt;
 final  int delayMs;

/// Create a copy of CoreSessionState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreSessionState_ReconnectingCopyWith<CoreSessionState_Reconnecting> get copyWith => _$CoreSessionState_ReconnectingCopyWithImpl<CoreSessionState_Reconnecting>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreSessionState_Reconnecting&&(identical(other.attempt, attempt) || other.attempt == attempt)&&(identical(other.delayMs, delayMs) || other.delayMs == delayMs));
}


@override
int get hashCode {
    return Object.hash(runtimeType,attempt,delayMs);
}

@override
String toString() {
    return 'CoreSessionState.reconnecting(attempt: $attempt, delayMs: $delayMs)';
}


}

/// @nodoc
abstract mixin class $CoreSessionState_ReconnectingCopyWith<$Res> implements $CoreSessionStateCopyWith<$Res> {
  factory $CoreSessionState_ReconnectingCopyWith(CoreSessionState_Reconnecting value, $Res Function(CoreSessionState_Reconnecting) _then) = _$CoreSessionState_ReconnectingCopyWithImpl;
@useResult
$Res call({
 int attempt, int delayMs
});




}
/// @nodoc
class _$CoreSessionState_ReconnectingCopyWithImpl<$Res>
    implements $CoreSessionState_ReconnectingCopyWith<$Res> {
  _$CoreSessionState_ReconnectingCopyWithImpl(this._self, this._then);

  final CoreSessionState_Reconnecting _self;
  final $Res Function(CoreSessionState_Reconnecting) _then;

/// Create a copy of CoreSessionState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? attempt = null,Object? delayMs = null,}) {
  return _then(CoreSessionState_Reconnecting(
attempt: null == attempt ? _self.attempt : attempt // ignore: cast_nullable_to_non_nullable
as int,delayMs: null == delayMs ? _self.delayMs : delayMs // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc
mixin _$PublisherSignal {

 String get sdp;
/// Create a copy of PublisherSignal
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PublisherSignalCopyWith<PublisherSignal> get copyWith => _$PublisherSignalCopyWithImpl<PublisherSignal>(this as PublisherSignal, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as PublisherSignal;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PublisherSignal&&(identical(other.sdp, _this.sdp) || other.sdp == _this.sdp));
}


@override
int get hashCode {
  final _this = this as PublisherSignal;
  return Object.hash(runtimeType,_this.sdp);
}

@override
String toString() {
  final _this = this as PublisherSignal;
  return 'PublisherSignal(sdp: ${_this.sdp})';
}


}

/// @nodoc
abstract mixin class $PublisherSignalCopyWith<$Res>  {
  factory $PublisherSignalCopyWith(PublisherSignal value, $Res Function(PublisherSignal) _then) = _$PublisherSignalCopyWithImpl;
@useResult
$Res call({
 String sdp
});




}
/// @nodoc
class _$PublisherSignalCopyWithImpl<$Res>
    implements $PublisherSignalCopyWith<$Res> {
  _$PublisherSignalCopyWithImpl(this._self, this._then);

  final PublisherSignal _self;
  final $Res Function(PublisherSignal) _then;

/// Create a copy of PublisherSignal
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? sdp = null,}) {
  return _then(_self.copyWith(
sdp: null == sdp ? _self.sdp : sdp // ignore: cast_nullable_to_non_nullable
as String,
  ));
}

}


/// Adds pattern-matching-related methods to [PublisherSignal].
extension PublisherSignalPatterns on PublisherSignal {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( PublisherSignal_Answer value)?  answer,TResult Function( PublisherSignal_IceCandidate value)?  iceCandidate,required TResult orElse(),}){
final _that = this;
switch (_that) {
case PublisherSignal_Answer() when answer != null:
return answer(_that);case PublisherSignal_IceCandidate() when iceCandidate != null:
return iceCandidate(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( PublisherSignal_Answer value)  answer,required TResult Function( PublisherSignal_IceCandidate value)  iceCandidate,}){
final _that = this;
switch (_that) {
case PublisherSignal_Answer():
return answer(_that);case PublisherSignal_IceCandidate():
return iceCandidate(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( PublisherSignal_Answer value)?  answer,TResult? Function( PublisherSignal_IceCandidate value)?  iceCandidate,}){
final _that = this;
switch (_that) {
case PublisherSignal_Answer() when answer != null:
return answer(_that);case PublisherSignal_IceCandidate() when iceCandidate != null:
return iceCandidate(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String sdp)?  answer,TResult Function( String sdp,  String? mid,  int? mLine)?  iceCandidate,required TResult orElse(),}) {final _that = this;
switch (_that) {
case PublisherSignal_Answer() when answer != null:
return answer(_that.sdp);case PublisherSignal_IceCandidate() when iceCandidate != null:
return iceCandidate(_that.sdp,_that.mid,_that.mLine);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String sdp)  answer,required TResult Function( String sdp,  String? mid,  int? mLine)  iceCandidate,}) {final _that = this;
switch (_that) {
case PublisherSignal_Answer():
return answer(_that.sdp);case PublisherSignal_IceCandidate():
return iceCandidate(_that.sdp,_that.mid,_that.mLine);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String sdp)?  answer,TResult? Function( String sdp,  String? mid,  int? mLine)?  iceCandidate,}) {final _that = this;
switch (_that) {
case PublisherSignal_Answer() when answer != null:
return answer(_that.sdp);case PublisherSignal_IceCandidate() when iceCandidate != null:
return iceCandidate(_that.sdp,_that.mid,_that.mLine);case _:
  return null;

}
}

}

/// @nodoc


class PublisherSignal_Answer extends PublisherSignal {
  const PublisherSignal_Answer({required this.sdp}): super._();
  

@override final  String sdp;

/// Create a copy of PublisherSignal
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PublisherSignal_AnswerCopyWith<PublisherSignal_Answer> get copyWith => _$PublisherSignal_AnswerCopyWithImpl<PublisherSignal_Answer>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is PublisherSignal_Answer&&(identical(other.sdp, sdp) || other.sdp == sdp));
}


@override
int get hashCode {
    return Object.hash(runtimeType,sdp);
}

@override
String toString() {
    return 'PublisherSignal.answer(sdp: $sdp)';
}


}

/// @nodoc
abstract mixin class $PublisherSignal_AnswerCopyWith<$Res> implements $PublisherSignalCopyWith<$Res> {
  factory $PublisherSignal_AnswerCopyWith(PublisherSignal_Answer value, $Res Function(PublisherSignal_Answer) _then) = _$PublisherSignal_AnswerCopyWithImpl;
@override @useResult
$Res call({
 String sdp
});




}
/// @nodoc
class _$PublisherSignal_AnswerCopyWithImpl<$Res>
    implements $PublisherSignal_AnswerCopyWith<$Res> {
  _$PublisherSignal_AnswerCopyWithImpl(this._self, this._then);

  final PublisherSignal_Answer _self;
  final $Res Function(PublisherSignal_Answer) _then;

/// Create a copy of PublisherSignal
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? sdp = null,}) {
  return _then(PublisherSignal_Answer(
sdp: null == sdp ? _self.sdp : sdp // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class PublisherSignal_IceCandidate extends PublisherSignal {
  const PublisherSignal_IceCandidate({required this.sdp, this.mid, this.mLine}): super._();
  

@override final  String sdp;
 final  String? mid;
 final  int? mLine;

/// Create a copy of PublisherSignal
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PublisherSignal_IceCandidateCopyWith<PublisherSignal_IceCandidate> get copyWith => _$PublisherSignal_IceCandidateCopyWithImpl<PublisherSignal_IceCandidate>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is PublisherSignal_IceCandidate&&(identical(other.sdp, sdp) || other.sdp == sdp)&&(identical(other.mid, mid) || other.mid == mid)&&(identical(other.mLine, mLine) || other.mLine == mLine));
}


@override
int get hashCode {
    return Object.hash(runtimeType,sdp,mid,mLine);
}

@override
String toString() {
    return 'PublisherSignal.iceCandidate(sdp: $sdp, mid: $mid, mLine: $mLine)';
}


}

/// @nodoc
abstract mixin class $PublisherSignal_IceCandidateCopyWith<$Res> implements $PublisherSignalCopyWith<$Res> {
  factory $PublisherSignal_IceCandidateCopyWith(PublisherSignal_IceCandidate value, $Res Function(PublisherSignal_IceCandidate) _then) = _$PublisherSignal_IceCandidateCopyWithImpl;
@override @useResult
$Res call({
 String sdp, String? mid, int? mLine
});




}
/// @nodoc
class _$PublisherSignal_IceCandidateCopyWithImpl<$Res>
    implements $PublisherSignal_IceCandidateCopyWith<$Res> {
  _$PublisherSignal_IceCandidateCopyWithImpl(this._self, this._then);

  final PublisherSignal_IceCandidate _self;
  final $Res Function(PublisherSignal_IceCandidate) _then;

/// Create a copy of PublisherSignal
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? sdp = null,Object? mid = freezed,Object? mLine = freezed,}) {
  return _then(PublisherSignal_IceCandidate(
sdp: null == sdp ? _self.sdp : sdp // ignore: cast_nullable_to_non_nullable
as String,mid: freezed == mid ? _self.mid : mid // ignore: cast_nullable_to_non_nullable
as String?,mLine: freezed == mLine ? _self.mLine : mLine // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc
mixin _$SecretUpdateView {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SecretUpdateView);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SecretUpdateView()';
}


}

/// @nodoc
class $SecretUpdateViewCopyWith<$Res>  {
$SecretUpdateViewCopyWith(SecretUpdateView _, $Res Function(SecretUpdateView) __);
}


/// Adds pattern-matching-related methods to [SecretUpdateView].
extension SecretUpdateViewPatterns on SecretUpdateView {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SecretUpdateView_Unchanged value)?  unchanged,TResult Function( SecretUpdateView_Clear value)?  clear,TResult Function( SecretUpdateView_Set value)?  set_,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SecretUpdateView_Unchanged() when unchanged != null:
return unchanged(_that);case SecretUpdateView_Clear() when clear != null:
return clear(_that);case SecretUpdateView_Set() when set_ != null:
return set_(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SecretUpdateView_Unchanged value)  unchanged,required TResult Function( SecretUpdateView_Clear value)  clear,required TResult Function( SecretUpdateView_Set value)  set_,}){
final _that = this;
switch (_that) {
case SecretUpdateView_Unchanged():
return unchanged(_that);case SecretUpdateView_Clear():
return clear(_that);case SecretUpdateView_Set():
return set_(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SecretUpdateView_Unchanged value)?  unchanged,TResult? Function( SecretUpdateView_Clear value)?  clear,TResult? Function( SecretUpdateView_Set value)?  set_,}){
final _that = this;
switch (_that) {
case SecretUpdateView_Unchanged() when unchanged != null:
return unchanged(_that);case SecretUpdateView_Clear() when clear != null:
return clear(_that);case SecretUpdateView_Set() when set_ != null:
return set_(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  unchanged,TResult Function()?  clear,TResult Function( String value)?  set_,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SecretUpdateView_Unchanged() when unchanged != null:
return unchanged();case SecretUpdateView_Clear() when clear != null:
return clear();case SecretUpdateView_Set() when set_ != null:
return set_(_that.value);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  unchanged,required TResult Function()  clear,required TResult Function( String value)  set_,}) {final _that = this;
switch (_that) {
case SecretUpdateView_Unchanged():
return unchanged();case SecretUpdateView_Clear():
return clear();case SecretUpdateView_Set():
return set_(_that.value);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  unchanged,TResult? Function()?  clear,TResult? Function( String value)?  set_,}) {final _that = this;
switch (_that) {
case SecretUpdateView_Unchanged() when unchanged != null:
return unchanged();case SecretUpdateView_Clear() when clear != null:
return clear();case SecretUpdateView_Set() when set_ != null:
return set_(_that.value);case _:
  return null;

}
}

}

/// @nodoc


class SecretUpdateView_Unchanged extends SecretUpdateView {
  const SecretUpdateView_Unchanged(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SecretUpdateView_Unchanged);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SecretUpdateView.unchanged()';
}


}




/// @nodoc


class SecretUpdateView_Clear extends SecretUpdateView {
  const SecretUpdateView_Clear(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SecretUpdateView_Clear);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SecretUpdateView.clear()';
}


}




/// @nodoc


class SecretUpdateView_Set extends SecretUpdateView {
  const SecretUpdateView_Set({required this.value}): super._();
  

 final  String value;

/// Create a copy of SecretUpdateView
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SecretUpdateView_SetCopyWith<SecretUpdateView_Set> get copyWith => _$SecretUpdateView_SetCopyWithImpl<SecretUpdateView_Set>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SecretUpdateView_Set&&(identical(other.value, value) || other.value == value));
}


@override
int get hashCode {
    return Object.hash(runtimeType,value);
}

@override
String toString() {
    return 'SecretUpdateView.set_(value: $value)';
}


}

/// @nodoc
abstract mixin class $SecretUpdateView_SetCopyWith<$Res> implements $SecretUpdateViewCopyWith<$Res> {
  factory $SecretUpdateView_SetCopyWith(SecretUpdateView_Set value, $Res Function(SecretUpdateView_Set) _then) = _$SecretUpdateView_SetCopyWithImpl;
@useResult
$Res call({
 String value
});




}
/// @nodoc
class _$SecretUpdateView_SetCopyWithImpl<$Res>
    implements $SecretUpdateView_SetCopyWith<$Res> {
  _$SecretUpdateView_SetCopyWithImpl(this._self, this._then);

  final SecretUpdateView_Set _self;
  final $Res Function(SecretUpdateView_Set) _then;

/// Create a copy of SecretUpdateView
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? value = null,}) {
  return _then(SecretUpdateView_Set(
value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

// dart format on
