#!/bin/bash
# SPDX-License-Identifier: Apache-2.0 (br2-jarvis)
# Convert one part of the encoder with Pulsar2 (16-bit, AX630C) -> <dir>/model/haas-enc<n>.axmodel
#
#   tools/haas-npu/convert.sh <dir> <1|2|3>
#     PULSAR2=<image>   docker image of Pulsar2 (default: pulsar2:9.0)
#
# <dir> holds onnx/s<n>.onnx (export.py, onnxslim) and calib/*.tar (calib.py).
set -euo pipefail
[ $# = 2 ] && [ -d "$1" ] || { sed -n '3,8p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
D=$(cd "$1" && pwd); n=$2
case $n in 1) in=mel ;; 2) in=h1 ;; 3) in=h2 ;; *) echo "part 1, 2 or 3" >&2; exit 2 ;; esac
mkdir -p "$D/build" "$D/model"
python3 - "$in" > "$D/build/s$n.json" <<'P'
import json, sys
inputs = (sys.argv[1], "attn_mask", "frame_mask")
print(json.dumps({
    "model_type": "ONNX", "npu_mode": "NPU2",
    "quant": {
        "input_configs": [{"tensor_name": i, "calibration_dataset": f"calib/{i}.tar", "calibration_format": "Numpy",
                           "calibration_size": 16} for i in inputs],
        "calibration_method": "MinMax", "precision_analysis": False,
        "layer_configs": [{"start_tensor_names": ["DEFAULT"], "end_tensor_names": ["DEFAULT"], "data_type": "U16"}]},
    "input_processors": [{"tensor_name": i, "src_dtype": "FP32"} for i in inputs],
    "compiler": {"check": 0}}, indent=1))
P
docker run --rm -v "$D":/data -w /data --entrypoint /bin/bash "${PULSAR2:-pulsar2:9.0}" -c "
  /opt/pulsar2/pulsar2 build --target_hardware AX620E --input onnx/s$n.onnx --config build/s$n.json \
    --output_dir build/s$n --output_name encoder.axmodel; r=\$?
  chown -R $(id -u):$(id -g) build; exit \$r" > "$D/build/s$n.log" 2>&1 || { tail -20 "$D/build/s$n.log" >&2; exit 1; }
cp "$D/build/s$n/encoder.axmodel" "$D/model/haas-enc$n.axmodel"
ls -l "$D/model/haas-enc$n.axmodel"
