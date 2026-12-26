# ettochan(エットちゃん)

Offline Japanese voice assistant for the M5Stack Module LLM (AX630C), built with Buildroot.

M5Stack の [Module LLM](https://docs.m5stack.com/ja/module/Module-LLM)(AX630C)を、**単体で動く日本語の音声対話機**にする Buildroot 外部ツリー(`BR2_EXTERNAL`)です。
音声認識、言語モデル、音声合成、呼びかけ検出のすべてが本体の中で動きます。会話にネットワークは使いません。

「エットちゃん、富士山の高さは何メートルですか」のように呼びかけて使います。

ソースの中では `br2-jarvis`、`jarvis-*` という名前を使っています。

個人の実験的なプロジェクトです。M5Stack、AXERA、各モデルの作者とは関係ありません。

## 構成

- **呼びかけ検出** `jarvis-wake`: wakehubert-tiny の特徴量と「エットちゃん」の判定モデル(CPU、ONNX Runtime)
- **音声認識** `jarvis-haas`: Haas-ja-v1.5。エンコーダーは NPU、デコーダーは CPU(ポート 8002)
- **言語モデル** `jarvis-axllm` と `jarvis-llm-api`: TinySwallow-1.5B(NPU、ポート 8090 と 8000)
- **音声合成** `jarvis-chibi`: chibi-tts。読みは LexiBit-Yomi(CPU、ポート 8001)
- **対話** `jarvis-talk`: 内蔵マイクとスピーカーで上の 4 つをつなぐ。起動時に自動で始まる
- **状態表示** `jarvis-status`: 起動音、音声の案内、LED
- **USB 接続** `jarvis-usb-gadget`: PC とのネットワークとシリアルコンソール
- **THINKLET 接続** `jarvis-tether`: THINKLET の USB テザリング(任意)
- **NPU** `axera-npu-runtime`: AXERA のライブラリと、カーネルモジュールの読み込み

8000、8001、8002 は OpenAI 互換の API です。

## 必要なもの

- M5Stack Module LLM(eMMC 32 GB)
- x86_64 の Linux(Ubuntu 22.04 で確認)、空き容量 約 20 GB
- [Buildroot が必要とするパッケージ](https://buildroot.org/downloads/manual/manual.html#requirement)と `git`、`curl`、`zip`

## ビルド

```sh
git clone https://github.com/kinneko/ettochan.git
cd ettochan
tools/build.sh
```

Buildroot と M5Stack の外部ツリーを決まった版で取得し、ビルドしてライセンス情報(`legal-info`)まで集めます。
できあがるのは `work/build/output/M5_LLM_buildroot_<日付>.axp` です。

設定の変更や一部だけの作り直しには、ターゲットを渡します。

```sh
tools/build.sh menuconfig
tools/build.sh jarvis-talk-rebuild
```

## 書き込み

**元の内容は消えます。先に必要なデータを控えてください。**

- PC から: M5Stack の [ファームウェア更新の手順](https://docs.m5stack.com/ja/module/Module-LLM)で、`.axp` を書き込む
- SD カードから: `tools/make-sdupdate.py` で更新用のファイルを作る。既定では rootfs だけを書き換える。使える条件はファイルの先頭の説明を参照

## NPU ドライバーとモデル

イメージには入っていません。書き込んだあと PC から送ります。`<host>` は Module LLM のアドレスです(USB 接続なら `192.168.77.1`)。

```sh
tools/push-axera-ko.sh <host>
tools/push-models.sh --tinyswallow-download <host>
tools/push-models.sh --haas-download <host>
```

- `push-axera-ko.sh` は、M5Stack の配布物から AXERA のカーネルモジュールを取り出して入れます。
- `--haas-download` は、Haas-ja-v1.5 を AX630C 用に変換したファイル(639 MB)を、このリポジトリのリリースから取得します。自分で変換する手順は [tools/haas-npu](tools/haas-npu/README.md) にあります。
- chibi-tts と LexiBit-Yomi のモデルは、ビルド時に取得されてイメージに入ります。

すべて送ったら、本体を再起動してください。次からは起動するだけで対話が始まります。

入っているかどうかは、本体で `jarvis-models status` を実行すると分かります。

## 使い方と設定

- 「エットちゃん」と呼び、続けて話します。呼びかけだけなら「はい。」と返事をします。
- 答えのあと 10 秒間は、呼びかけなしで続けて話せます。何も話さなければ「対話を終わります。」と言って終わり、次はまた呼びかけが必要です。
- 設定は `/etc/default/jarvis-talk`(呼びかけなど)と `/etc/default/jarvis-voice`(声)にあります。変えたら `systemctl restart jarvis-talk` を実行します。
- 自動起動を止めるには `systemctl disable --now jarvis-talk` を実行します。
- 別の呼びかけは、`manifest.json` と `head.onnx` を入れたフォルダーを `/opt/jarvis/wake` に置いて追加します。

## 安全のために

- **root の初期パスワードは `root` で、SSH が有効です。** 最初に `passwd` で変えてください。
- 音声や言語モデルの API には認証がありません。信頼できるネットワークだけで使ってください。
- 音声はメモリー上だけで扱い、保存しません。既定では、話した内容もログに残しません。

## 分かっている課題

- 周りの音(動画など)が続くと、呼びかけなしの会話が続いてしまうことがあります。
- 周りがうるさいと、「はい。」の返事が遅れることがあります。
- 話している間はマイクを聞かないので、途中で割り込めません。

## ライセンス

このリポジトリで書いたコードは、特に断りがなければ [MIT](LICENSE) です。`jarvis-haas` と `jarvis-chibi` のサーバーは Apache-2.0、カーネルのパッチは GPL-2.0 です。
取得する部品とモデルにはそれぞれのライセンスがあります。**ビルドしたイメージを配布する前に、必ず [THIRD_PARTY.md](THIRD_PARTY.md) を読んでください。**
