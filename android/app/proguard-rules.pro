# FlSpeak Android R8 / ProGuard 保活规则

# 保留所有 native JNI 方法签名（供 flspeak_ffi / ndk_context / cpal AAudio 桥接调用）。
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}

# 保留 FlSpeak 宿主包下的 Activity、前台服务、音频路由控制器及数据载体。
-keep class com.dr1mh4x.flspeak.** { *; }

# 保留 WebRTC 与 flutter_webrtc 插件反射类，避免屏幕共享与音频路由被 R8 裁剪。
-keep class org.webrtc.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
-dontwarn org.webrtc.**
-dontwarn com.cloudwebrtc.webrtc.**
