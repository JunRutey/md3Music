# ALAC native 库构建参数（与 Android.mk 配套）。
#
# 本项目只支持 arm64-v8a，不再交叉编译 armeabi-v7a / x86 / x86_64。
# minSdk 与 app/build.gradle.kts 的 minSdkVersion 保持一致（21）。
APP_PLATFORM := android-21
APP_ABI      := arm64-v8a
APP_STL      := c++_static
APP_CPPFLAGS := -std=c++17 -fexceptions -frtti
