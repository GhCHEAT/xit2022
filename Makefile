ARCHS = arm64
TARGET = iphone:clang:latest:12.0
INSTALL_TARGET_PROCESSES = FreeFire

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ffsamel
ffsamel_FILES = Tweak.x
ffsamel_CFLAGS = -fobjc-arc -DUSE_DOBBY -Ivendor/dobby/include
ffsamel_LDFLAGS = vendor/dobby/libdobby.a -lc++
ffsamel_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
