# Sendspin player for Apple TV 3 (Apple TV Software 7.x / iOS 8.4.x, armv7).
# Needs the Xcode Command Line Tools, ldid (brew install ldid) and vendor/sdk
# (created by tools/setup-sdk.sh).
#
#   make                 build build/SendspinTV.frappliance
#   make install IP=...  copy it to a jailbroken Apple TV and restart its UI
#   make uninstall IP=.. remove it
#   make log IP=...      follow the app log
#   make mac             build the Mac test harness (build/mac/*)
#   make test PY=...     crypto and Noise interop tests (PY needs `cryptography` and `noiseprotocol`)

SDK      := vendor/sdk/iPhoneOS9.3.sdk
TARGET   := armv7-apple-ios8.0
NAME     := SendspinTV
BUNDLE   := build/$(NAME).frappliance
CORE_C   := $(wildcard src/core/*.c)
CORE_M   := $(wildcard src/core/*.m)
UI_M     := $(wildcard src/ui/*.m)
OBJS     := $(patsubst src/%.c,build/obj/%.o,$(CORE_C)) $(patsubst src/%.m,build/obj/%.o,$(CORE_M) $(UI_M))
HEADERS  := $(wildcard src/core/*.h src/ui/*.h)
WARN     := -Wall -Wno-unused-function -Wno-deprecated-declarations -Wno-objc-property-no-attribute
CFLAGS   := -target $(TARGET) -isysroot $(SDK) -Os -g $(WARN) -Isrc/core -Isrc/ui
# Linked without -fobjc-arc on purpose: the driver would demand libarclite, which iOS 8 doesn't need.
LDFLAGS  := -target $(TARGET) -isysroot $(SDK) -bundle -undefined dynamic_lookup \
            -framework Foundation -framework UIKit -framework AVFoundation -framework AudioToolbox \
            -framework QuartzCore -framework CoreGraphics -framework CoreImage \
            -framework CoreMedia -framework CoreVideo -Wl,-w
ATV      := tools/atv.sh $(IP)
DEST     := /Applications/AppleTV.app/Appliances/$(NAME).frappliance
PY       ?= python3

# The reusable toolkit (the FRKit submodule): BackRow plumbing and the system-wide Now Playing.
# If FRKit/ is empty: git submodule update --init FRKit
FRK_DIR  := FRKit
all:
include $(FRK_DIR)/framework.mk
FRK_CFLAGS += -fobjc-arc
CFLAGS   += -I$(FRK_DIR)
OBJS     += $(FRK_OBJS)
HEADERS  += $(FRK_HDRS)

all: $(BUNDLE)

$(FRK_DIR)/framework.mk:
	@echo "FRKit missing: run git submodule update --init FRKit"; exit 1

$(SDK):
	@echo "SDK missing: run tools/setup-sdk.sh first"; exit 1

build/obj/%.o: src/%.c $(HEADERS) | $(SDK)
	@mkdir -p $(dir $@)
	clang $(CFLAGS) -c $< -o $@

build/obj/%.o: src/%.m $(HEADERS) | $(SDK)
	@mkdir -p $(dir $@)
	clang $(CFLAGS) -fobjc-arc -c $< -o $@

$(BUNDLE): $(OBJS) Info.plist $(wildcard Resources/* Resources/*/*)
	@rm -rf $(BUNDLE) && mkdir -p $(BUNDLE)
	clang $(LDFLAGS) -o $(BUNDLE)/$(NAME) $(OBJS)
	cp Info.plist $(BUNDLE)/Info.plist
	cp -R Resources/* $(BUNDLE)/
	ldid -S $(BUNDLE)/$(NAME)
	@echo "built $(BUNDLE)"

install: $(BUNDLE)
	@test -n "$(IP)" || (echo "usage: make install IP=<apple tv address>"; exit 1)
	tools/install.sh $(IP)

uninstall:
	@test -n "$(IP)" || (echo "usage: make uninstall IP=<apple tv address>"; exit 1)
	$(ATV) 'rm -rf $(DEST); killall AppleTV'

log:
	$(ATV) 'tail -n 200 -f /var/mobile/Library/Logs/SendspinTV.log'

# ---- Mac test harness ---------------------------------------------------------
MAC_FLAGS := -O1 -g -Wall -Wextra -Wno-unused-parameter -Isrc/core

mac: build/mac/sstest build/mac/crypto_cli build/mac/noise_cli

build/mac/sstest: tools/mac/sstest.m $(CORE_C) $(CORE_M) $(wildcard src/core/*.h)
	@mkdir -p build/mac
	clang $(MAC_FLAGS) -fobjc-arc -framework Foundation -framework AudioToolbox -framework CoreAudio -o $@ tools/mac/sstest.m $(CORE_M) $(CORE_C)

build/mac/crypto_cli: tools/mac/crypto_cli.c src/core/SSCrypto.c src/core/SSCrypto.h
	@mkdir -p build/mac
	clang $(MAC_FLAGS) -o $@ tools/mac/crypto_cli.c src/core/SSCrypto.c

build/mac/noise_cli: tools/mac/noise_cli.c src/core/SSNoise.c src/core/SSCrypto.c src/core/SSNoise.h
	@mkdir -p build/mac
	clang $(MAC_FLAGS) -o $@ tools/mac/noise_cli.c src/core/SSNoise.c src/core/SSCrypto.c

test: mac
	$(PY) tools/mac/crypto_test.py build/mac/crypto_cli
	$(PY) tools/mac/noise_test.py build/mac/noise_cli
	SS_TOKEN=1 build/mac/sstest build/mac/token-test.json | grep TOKEN_VECTOR

clean:
	rm -rf build

.PHONY: all install uninstall log mac test clean
