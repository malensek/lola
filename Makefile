BIN     = lola
CC      = clang
CFLAGS  = -fobjc-arc -O2 -Wall -Wextra -mmacosx-version-min=12.0
LDFLAGS = -framework AppKit -framework Carbon
PREFIX ?= $(HOME)/.local
LAUNCH_AGENTS_DIR ?= $(HOME)/Library/LaunchAgents
LAUNCH_AGENT = $(LAUNCH_AGENTS_DIR)/net.malensek.lola.plist

all: $(BIN)

$(BIN): main.m Makefile
	$(CC) $(CFLAGS) main.m $(LDFLAGS) -o $@

install: all
	install -d "$(PREFIX)/bin"
	install -m 755 $(BIN) "$(PREFIX)/bin/$(BIN)"

install-launchagent: install
	install -d "$(LAUNCH_AGENTS_DIR)"
	install -m 644 net.malensek.lola.plist "$(LAUNCH_AGENT)"
	plutil -insert ProgramArguments.0 -string "$$(cd "$(PREFIX)" && pwd)/bin/$(BIN)" "$(LAUNCH_AGENT)"

remove-launchagent:
	@if launchctl print "gui/$$(id -u)/net.malensek.lola" >/dev/null 2>&1; then \
		launchctl bootout "gui/$$(id -u)/net.malensek.lola" || exit $$?; \
	fi
	rm -f "$(LAUNCH_AGENT)"

clean:
	rm -f $(BIN)

.PHONY: all install install-launchagent remove-launchagent clean
