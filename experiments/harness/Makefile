INI_SRC ?= ../inih
CJSON_SRC ?= ../cJSON
CFLAGS ?= -std=c99 -O2 -g -Wall -Wextra
OUT ?= bin

.PHONY: all
all: $(OUT)/inih-target $(OUT)/cjson-target

$(OUT)/inih-target: file_main.c inih_target.c parse_input.h $(INI_SRC)/ini.c $(INI_SRC)/ini.h
	mkdir -p "$(OUT)"
	$(CC) $(CPPFLAGS) $(CFLAGS) -I"$(INI_SRC)" file_main.c inih_target.c "$(INI_SRC)/ini.c" $(LDFLAGS) -o "$@"

$(OUT)/cjson-target: file_main.c cjson_target.c parse_input.h $(CJSON_SRC)/cJSON.c $(CJSON_SRC)/cJSON.h
	mkdir -p "$(OUT)"
	$(CC) $(CPPFLAGS) $(CFLAGS) -I"$(CJSON_SRC)" file_main.c cjson_target.c "$(CJSON_SRC)/cJSON.c" $(LDFLAGS) -lm -o "$@"
