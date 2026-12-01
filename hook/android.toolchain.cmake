# Cargo's cmake crate loads this for target dependencies only. Match the NDK,
# ABI and minimum API supplied by Flutter instead of CMake's Android defaults.
set(ANDROID_NDK "$ENV{POEMATH_ANDROID_NDK}")
set(ANDROID_ABI "$ENV{POEMATH_ANDROID_ABI}")
set(ANDROID_PLATFORM "android-$ENV{POEMATH_ANDROID_API}")
include("${ANDROID_NDK}/build/cmake/android.toolchain.cmake")
