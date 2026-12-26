# Haas-ja-v1.5 を AX630C 用に変換する

[Haas-ja-v1.5](https://huggingface.co/third-intelligence/Haas-ja-v1.5) のエンコーダーを 8 層ずつ 3 つに分け、Pulsar2 で NPU 用(16 ビット)に変換します。デコーダーは CPU で動くので、重みを 1 つのファイルに書き出します。

**使うだけなら変換は不要です。** `tools/push-models.sh --haas-download <host>` で変換済みのファイルを取得できます。

## 用意するもの

- メモリー 8 GB 以上(スワップも 4 GB ほど)と、Docker の動く x86_64 の Linux
- [Haas-ASR](https://github.com/third-intelligence/Haas-ASR)(確認した版は `b4c7a4f`)と、その手順で作った Python 環境。加えて `onnxruntime`、`onnxslim`、`soundfile`
- `Haas-ja-v1.5.nemo`(上のモデルのページから)
- [Pulsar2](https://huggingface.co/AXERA-TECH/Pulsar2) 9.0 の Docker イメージ。このリポジトリには含まれない
- 調整用の日本語の音声。16 kHz モノラルの WAV を 96 個以上。公開したモデルでは [FLEURS](https://huggingface.co/datasets/google/fleurs) の `ja_jp` の dev(CC BY 4.0)を使った

## 手順

```sh
A="--repo <Haas-ASR> --nemo <Haas-ja-v1.5.nemo> --out work/haas"
python tools/haas-npu/export.py $A
for i in 1 2 3; do onnxslim work/haas/onnx/s${i}_raw.onnx work/haas/onnx/s$i.onnx; done
python tools/haas-npu/calib.py mel $A --wavs <WAV のフォルダー>
python tools/haas-npu/calib.py hidden --out work/haas
for i in 1 2 3; do tools/haas-npu/convert.sh work/haas $i; done
```

`work/haas/model/` に 6 つのファイルができます。

自分で変換したファイルは、公開したものと内容が一致しないことがあります。その場合は `package/jarvis-models/src/models.sha256` の値と大きさを書き換えてからイメージを作ってください。

```sh
tools/push-models.sh --haas work/haas/model <host>
```

ライセンス: ここのスクリプトは Apache-2.0 です。変換したモデルは Haas-ja-v1.5 と同じ Apache-2.0 に従います。
