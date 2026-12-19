#!/bin/sh
# Kudos original code. Builds test_kokoro_onnx.c with AddressSanitizer against an ONNX Runtime Linux release
# (ORT_DIR, the unpacked onnxruntime-linux-x64-<version> folder) and runs it on the models gen_models.py writes.
# Needs the onnx Python package. Not part of verify.sh: the Mac has no Linux ONNX Runtime.
#   usage: ORT_DIR=/path/to/onnxruntime-linux-x64-1.27.1 sh Tests/kokoro-onnx/run.sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
: "${ORT_DIR:?set ORT_DIR to an unpacked onnxruntime-linux-x64 release}"
BUILD="$HERE/build"
mkdir -p "$BUILD/include/onnxruntime"
cp "$ORT_DIR"/include/*.h "$BUILD/include/onnxruntime/"
python3 -I "$HERE/gen_models.py" "$BUILD/models"
cc -std=c11 -Wall -Wextra -Werror -g -fsanitize=address,undefined -fno-omit-frame-pointer \
  -I"$BUILD/include" -I"$ROOT/kudos-ao3-reader/Features/ReaderReadium" \
  -o "$BUILD/test_kokoro_onnx" "$HERE/test_kokoro_onnx.c" "$ROOT/kudos-ao3-reader/Features/ReaderReadium/KudosKokoroOnnx.c" \
  -L"$ORT_DIR/lib" -lonnxruntime -Wl,-rpath,"$ORT_DIR/lib"
ASAN_OPTIONS=detect_leaks=0 "$BUILD/test_kokoro_onnx" "$BUILD/models"
