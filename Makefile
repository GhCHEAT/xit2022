ARCHS = arm64
TARGET = iphone:clang:latest:13.0
INSTALL_TARGET_PROCESSES = FreeFire

TWEAK_NAME = ffsamel
ffsamel_FILES = Tweak.x Overlay.m
ffsamel_CFLAGS = -fobjc-arc -DUSE_DOBBY -Ivendor/dobby/include
ffsamel_LDFLAGS = vendor/dobby/libdobby.a -lc++
ffsamel_FRAMEWORKS = Foundation UIKit QuartzCore

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/tweak.mk
