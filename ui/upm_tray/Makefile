CC ?= gcc
OUT ?= upm-tray
CFLAGS := -O2 -Wall -Wextra \
  $(shell pkg-config --cflags ayatana-appindicator3-0.1 gtk+-3.0)
LIBS := $(shell pkg-config --libs ayatana-appindicator3-0.1 gtk+-3.0)

all: $(OUT)

$(OUT): upm_tray.c upm_tray_core.c upm_tray_core.h
	$(CC) $(CFLAGS) upm_tray.c upm_tray_core.c -o $@ $(LIBS)

test:
	@tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	$(CC) -O2 -Wall -Wextra upm_tray_core.c test_upm_tray.c \
	  -o "$$tmp/test_upm_tray" && \
	"$$tmp/test_upm_tray" "$$tmp" ../../src/i18n

clean:
	rm -f $(OUT)

.PHONY: all test clean
