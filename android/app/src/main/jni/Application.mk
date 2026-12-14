APP_OPTIM := release
APP_PLATFORM := android-24
APP_ABI := arm64-v8a
APP_CFLAGS := -O3 -DPKGNAME=com/batonvpn/app -DCLSNAME=TProxyService
# Android 15+ на телефонах с памятью страниц 16 КБ
APP_SUPPORT_FLEXIBLE_PAGE_SIZES := true
NDK_TOOLCHAIN_VERSION := clang
