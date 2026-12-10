cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "headless_bridge.cc"
  "main.cc"
  "my_application.cc"
  "screen_audio/screen_audio_capabilities.cc"
  "tray_manager.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

# 全局热键在纯 X11 下依赖 libX11 与 libXi（XInput2 被动原始按键事件）。
pkg_check_modules(X11 REQUIRED IMPORTED_TARGET x11)
pkg_check_modules(XI REQUIRED IMPORTED_TARGET xi)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::X11 PkgConfig::XI)
target_link_libraries(${BINARY_NAME} PRIVATE ${CMAKE_DL_LIBS})
target_compile_definitions(${BINARY_NAME} PRIVATE HAVE_X11=1)
if(FLSPEAK_PIPEWIRE_FOUND)
  target_compile_definitions(${BINARY_NAME} PRIVATE HAVE_LIBPIPEWIRE=1)
  target_include_directories(${BINARY_NAME} SYSTEM PRIVATE
    ${FLSPEAK_PIPEWIRE_INCLUDE_DIRS})
endif()
if(TARGET PkgConfig::FLSPEAK_PULSE)
  target_compile_definitions(${BINARY_NAME} PRIVATE HAVE_LIBPULSE=1)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::FLSPEAK_PULSE)
endif()

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
