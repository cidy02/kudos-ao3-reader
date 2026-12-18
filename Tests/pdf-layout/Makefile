# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
#
# Linux tests for KudosPDFLayout and KudosPDFParagraphs against PDFium's prebuilt Linux library.
#   make test        fetch PDFium (pinned, checksum checked), check the generated Unicode tables, build, run the C unit
#                    tests (allocation failures forced through KPP_TESTING) and the PDF harness
#   make update      rewrite expected/*.json from the current output (review the diff before committing)
#   make libreoffice also check PDFs written by LibreOffice (skipped when soffice is missing)

PDFIUM_TAG    := chromium%2F8206
PDFIUM_URL    := https://github.com/bblanchon/pdfium-binaries/releases/download/$(PDFIUM_TAG)/pdfium-linux-x64.tgz
PDFIUM_SHA256 := d9a0530e58ba813240eb699ad47c1c699e4dd6f967941b4a76ca1e9e61f38d89

BUILD   := build
PDFIUM  := $(BUILD)/pdfium-linux-x64
SRC     := ../../kudos-ao3-reader/Reading
CC      := clang
CFLAGS  := -std=c11 -O1 -g -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wstrict-prototypes -Werror \
           -isystem $(PDFIUM)/include -I$(SRC)
LDFLAGS := -L$(PDFIUM)/lib -lpdfium -lpthread -lm -Wl,-rpath,$(abspath $(PDFIUM))/lib
CORE    := $(SRC)/KudosPDFLayout.c $(SRC)/KudosPDFParagraphs.c
HEADERS := $(SRC)/KudosPDFLayout.h $(SRC)/KudosPDFParagraphs.h

.PHONY: test update libreoffice clean

test: $(BUILD)/test_layout $(BUILD)/kpl_dump
	python3 -I gen_unicode_tables.py --check
	python3 -I make_test_pdfs.py $(BUILD)/pdfs
	$(BUILD)/test_layout $(BUILD)/pdfs
	python3 -I run_tests.py $(BUILD)/kpl_dump $(BUILD)

libreoffice: $(BUILD)/kpl_dump
	python3 -I libreoffice_check.py $(BUILD)/kpl_dump $(BUILD)

update: $(BUILD)/kpl_dump
	python3 -I run_tests.py $(BUILD)/kpl_dump $(BUILD) --update

$(PDFIUM)/lib/libpdfium.so:
	mkdir -p $(PDFIUM)
	curl -fsSL -o $(BUILD)/pdfium-linux-x64.tgz "$(PDFIUM_URL)"
	echo "$(PDFIUM_SHA256)  $(BUILD)/pdfium-linux-x64.tgz" | sha256sum -c -
	tar -xzf $(BUILD)/pdfium-linux-x64.tgz -C $(PDFIUM)

$(BUILD)/test_layout: test_layout.c $(CORE) $(HEADERS) $(PDFIUM)/lib/libpdfium.so
	$(CC) $(CFLAGS) -DKPP_TESTING -o $@ test_layout.c $(CORE) $(LDFLAGS)

$(BUILD)/kpl_dump: kpl_dump.c $(CORE) $(HEADERS) $(PDFIUM)/lib/libpdfium.so
	$(CC) $(CFLAGS) -o $@ kpl_dump.c $(CORE) $(LDFLAGS)

clean:
	rm -rf $(BUILD)
