BIN     = lola
CC      = clang
CFLAGS  = -fobjc-arc -O2 -Wall -mmacosx-version-min=12.0
LDFLAGS = -framework AppKit -framework Carbon

all: $(BIN)

$(BIN): main.m Makefile
	$(CC) $(CFLAGS) main.m $(LDFLAGS) -o $@

clean:
	rm -f $(BIN)

.PHONY: all clean
