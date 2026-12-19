# Kudos original code. Writes the small ONNX models test_kokoro_onnx.c loads: each has Kokoro v1.0's three inputs
# (int64 tokens [1, n], float style [1, 256], float speed [1]) and one audio output computed from them.
#
#   good.onnx      audio is float32 [1, n] (as Kokoro v1.0)
#   half.onnx      audio is float16 [1, n] (a side-loaded export the glue must refuse)
#   int16.onnx     audio is int16 [1, n]
#
# usage: python3 -I gen_models.py OUTDIR   (needs the onnx package)
import os
import sys

import onnx
from onnx import TensorProto, helper


def model(out_type):
    tokens = helper.make_tensor_value_info("tokens", TensorProto.INT64, [1, "n"])
    style = helper.make_tensor_value_info("style", TensorProto.FLOAT, [1, 256])
    speed = helper.make_tensor_value_info("speed", TensorProto.FLOAT, [1])
    audio = helper.make_tensor_value_info("audio", out_type, [1, "n"])
    nodes = [
        helper.make_node("Cast", ["tokens"], ["tokens_f"], to=TensorProto.FLOAT),
        helper.make_node("Mul", ["tokens_f", "speed"], ["scaled"]),
        helper.make_node("ReduceMean", ["style"], ["style_mean"], keepdims=0),
        helper.make_node("Add", ["scaled", "style_mean"], ["audio_f"]),
    ]
    if out_type == TensorProto.FLOAT:
        nodes.append(helper.make_node("Identity", ["audio_f"], ["audio"]))
    else:
        nodes.append(helper.make_node("Cast", ["audio_f"], ["audio"], to=out_type))
    graph = helper.make_graph(nodes, "kokoro_shape", [tokens, style, speed], [audio])
    built = helper.make_model(graph, opset_imports=[helper.make_opsetid("", 13)])
    built.ir_version = 8
    onnx.checker.check_model(built)
    return built


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for name, kind in (("good", TensorProto.FLOAT), ("half", TensorProto.FLOAT16), ("int16", TensorProto.INT16)):
        onnx.save(model(kind), os.path.join(out, name + ".onnx"))


if __name__ == "__main__":
    main()
