# 使っている部品とライセンス

2026-12-26 時点で確認した内容です。法的な助言ではありません。正確な条件は、それぞれのライセンス本文を見てください。
イメージに入る全パッケージの一覧と本文は、ビルド後の `work/build/output/legal-info/` にできます。

## このリポジトリに入っているもの

- このプロジェクト(ソース中の名前は br2-jarvis)のコード: MIT(`LICENSE`)
- `package/jarvis-haas/src`: Apache-2.0。一部は [Haas-ASR](https://github.com/third-intelligence/Haas-ASR)(Apache-2.0)に基づく
- `package/jarvis-chibi/src`: Apache-2.0。一部は [chibindroid](https://github.com/kinneko/chibindroid)(Apache-2.0)、[LexiBit-Yomi](https://github.com/sizumita/lexibit-yomi)(Apache-2.0)、[Jarvis](https://github.com/judejulius/jarvis)(MIT)に基づく
- `package/jarvis-chibi/*.patch`: 変更先と同じ Apache-2.0
- `linux/patches/*.patch`: 変更先と同じ GPL-2.0
- `configs/jarvis_module_llm_defconfig`: M5Stack の設定(MIT、Copyright (c) 2024 M5Stack Technology CO LTD)に基づく
- `tools/haas-npu`: Apache-2.0。書き出しの処理は Haas-ASR(Apache-2.0)に基づく
- 「エットちゃん」の判定モデル: Apache-2.0。学習素材は `package/jarvis-wake/src/NOTICE` を参照
- 起動音: 計算で作った音。MIT

ライセンス本文は `LICENSES/` と各パッケージのフォルダーにあります。

## ビルド時に取得するもの

- [Buildroot](https://github.com/bootlin/buildroot)(bootlin 版 2023.02.10): GPL-2.0 以降
- [LLM_buildroot-external-m5stack](https://github.com/m5stack/LLM_buildroot-external-m5stack): MIT。中の起動用バイナリーは下の「注意」を参照
- [Linux 4.19.125 と AXERA の変更](https://github.com/dianjixz/module_LLM_linux): GPL-2.0
- [U-Boot 2020.04 と AXERA の変更](https://github.com/dianjixz/module_LLM_uboot): GPL-2.0 以降
- [AX620E BSP SDK](https://github.com/AXERA-TECH/ax620e_bsp_sdk) の NPU ライブラリ: BSD-3-Clause
- [StackFlow](https://github.com/m5stack/StackFlow) の LLM 実行部: MIT。中にある [cpp-httplib](https://github.com/yhirose/cpp-httplib)(MIT)を `jarvis-haas` でも使う
- [chibi-runtime](https://github.com/simulacra-inc/chibi-runtime) と LexiBit-Yomi の実行部: Apache-2.0
- [ONNX Runtime](https://github.com/microsoft/onnxruntime) 1.28.0: MIT
- Rust 1.95.0 と crate: MIT または Apache-2.0、Unicode-3.0
- BusyBox、systemd、alsa-utils などの基本ソフト: GPL-2.0、LGPL-2.1 ほか

## モデル

- 呼びかけの特徴量 [wakehubert-tiny](https://huggingface.co/TigreGotico/wakehubert-tiny): Apache-2.0。ビルド時に取得し、イメージに入る
- [chibi-tts](https://huggingface.co/simulacra-inc/chibi-tts)、[chibi-yomi](https://huggingface.co/simulacra-inc/chibi-yomi): Apache-2.0。イメージに入る
- [LexiBit-Yomi の辞書とモデル](https://huggingface.co/sizumita/lexibit-yomi): **CC BY-SA 4.0**。イメージに入る。配布時は出典の表示が必要で、辞書やモデルを改変して配るときは同じライセンスにする
- [Haas-ja-v1.5](https://huggingface.co/third-intelligence/Haas-ja-v1.5): Apache-2.0。イメージに入らない。AX630C 用に変換したものを、このリポジトリのリリースで配布する(変換には [Pulsar2](https://huggingface.co/AXERA-TECH/Pulsar2) を使用。配布ページの表示は BSD-3-Clause)
- [TinySwallow-1.5B-Instruct](https://huggingface.co/SakanaAI/TinySwallow-1.5B-Instruct)([AX630C 用の変換版](https://huggingface.co/taoki/TinySwallow-1.5B-Instruct-w8a16)): Apache-2.0。イメージに入らない。学習に Gemma の出力を使っているため、[Gemma の利用条件](https://ai.google.dev/gemma/terms)と[禁止事項](https://ai.google.dev/gemma/prohibited_use_policy)も守る必要がある。モデルカードには、研究開発用の試作で商用利用を意図しないという記載と、条件を守れば商用も可という記載の両方がある

## ビルドしたイメージを配布するときの注意

ソースコードの公開と違い、イメージ(`.axp`、`rootfs.img`)の配布には次の問題があります。

- **AXERA のカーネルモジュール**(`ax_sys`、`ax_cmm`、`ax_pool`、`ax_base`、`ax_npu`): GPL と宣言されているが、ソースが公開されていない。既定ではイメージに入れない。`BR2_PACKAGE_AXERA_NPU_RUNTIME_KMODS=y` で作ったイメージは配布しない
- **起動用のバイナリー**: `.axp` には、M5Stack の外部ツリーにある SPL、DDR 初期化、ATF、OP-TEE などのビルド済みファイルが入る。個別のライセンスとソースの所在を確認できていない。`tools/make-sdupdate.py` の既定の出力(rootfs だけ)には入らない
- **GPL と LGPL のソフト**: 対応するソースも提供する。`legal-info/sources` に大半が集まるが、Buildroot 自体、このリポジトリ、Linux と U-Boot の元のアーカイブ(`work/build/dl` の `linux-4.19.125.tar.gz` と `u-boot-2020.04.tar.bz2`)は別に添える
- **ライセンス本文と表示**: `legal-info/licenses` を添える。Linux、U-Boot、Arm のツールチェーン(イメージに入る glibc など)の本文は自動では集まらないので、それぞれのソースや配布元から加える
