# CV211 KVM for macOS

[English](README.md) | 日本語

ATEN CV211 / CV211CP（USB ラップトップ KVM コンソールアダプタ）を macOS で使うためのネイティブクライアントです。
純正クライアントは Java が必要で、ファームウェア V1.0.081 より前は USB 部分のライブラリが x86_64 専用だったため、Apple Silicon の Mac では動きませんでした。
このアプリは Java も管理者権限も root ヘルパーも使わず、Swift と IOUSBHost でプロトコルを実装し直しています。

## 機能

- 接続先の画面表示（ASPEED JPEG/VQ 映像のデコード、解像度の自動追従、ウィンドウに合わせた拡大縮小）
- キーボード入力（PS/2 Set 2。JIS キーボード対応、Command キーは Windows キーとして送信）
- マウス入力（絶対座標、左右中ボタン、ホイール）と、ポインタがずれたときのマウス同期
- Ctrl+Alt+Del の送信
- 仮想キーボード（PC 配列。US / JIS 切り替え、テンキー付き）：Win キー、F1〜F12、PrintScreen、Pause、Alt+Tab など、Mac 側で取られてしまうキーや Mac のキーボードにないキーを送れます
- 映像の自動調整（Auto Sync）：映像が上下左右にずれたり端が切れたりしたときに使います
- 仮想メディア：ISO イメージを、接続先に読み取り専用の CD として見せます
- CV211 のファームウェアバージョンを About 画面に表示
- 英語・日本語の UI（macOS の言語設定に従って切り替え）と、アプリ内ヘルプ

## 動作環境

- macOS 13 以降（Apple Silicon で動作確認）
- CV211 のファームウェア **V1.0.081 以降**（仮想ディスクが `IKVMDISK` という名前で見えます）。古いファームウェアには、このアプリが使う USB TCP モードがありません。ATEN のダウンロードページから更新してください。
- ビルドには Xcode Command Line Tools（`swiftc`、`cc`）が必要です。Xcode 本体は不要です。

## ビルド

```sh
make
```

`build/CV211 KVM.app` が生成されます。署名はアドホック署名です。

```sh
make install                              # /Applications にコピー
make install INSTALL_DIR=~/Applications   # 管理者権限なしの場合
```

## 初回起動

1. CV211 を USB で接続し、`build/CV211 KVM.app` を起動します。
2. **リムーバブルボリュームへのアクセス許可**：macOS が「リムーバブルボリューム上のファイルへのアクセス」の許可を求めるので「許可」を押します。アプリは CV211 の `IKVMDISK` ボリュームにファイルを書き込んで、CV211 を USB TCP モードに切り替えるためです。
   - ダイアログが見当たらない場合は「システム設定 → プライバシーとセキュリティ → ファイルとフォルダ → CV211 KVM → リムーバブルボリューム」をオンにします。
   - 許可するまでは接続できません。許可した後に ⌘R で再接続します。
   - アドホック署名なので、アプリをビルドし直すたびにこの許可をもう一度求められます。

## 使い方

| 操作 | メニュー | ショートカット |
|---|---|---|
| 仮想キーボードの表示／非表示 | キーボード | ⌘K |
| Ctrl+Alt+Del を送信 | キーボード | — |
| マウス同期 | キーボード | ⌘M |
| 再接続 | キーボード | ⌘R |
| 映像の自動調整 | 映像 | ⌘U |
| ISO イメージをマウント／取り外す | メディア | — |
| ヘルプ | ヘルプ | ⌘? |
| ログファイルを表示 | ヘルプ | — |
| 終了 | CV211 KVM | ⌘Q |

- ウィンドウが前面にあるとき、キーボードとマウスの操作は接続先に送られます。
- ウィンドウからフォーカスが外れると、押したままのキーはすべて解放されます。
- 自動調整の結果はデバイス側に保存されるので、接続し直しても調整し直す必要はありません。
- メディア › ISO イメージをマウント… を選ぶと、接続先に CD ドライブ（読み取り専用）として見えます。マウント中のファイル名はウィンドウのサブタイトルに出ます。切断したりアプリを終了したりすると取り外されます。Cmd+O / Cmd+E を Win+O / Win+E として接続先に送れるように、メディアメニューにはショートカットを付けていません。

### 仮想キーボード

- キーボード → 仮想キーボード（⌘K）で表示を切り替えます。表示中はメニューにチェックが付きます。
- パネルをクリックしても KVM ウィンドウのフォーカスは移らないので、物理キーボードと併用できます。
- Ctrl / Alt / Shift / Win は押すとロックされ、次に押したキーと組み合わせて送られます（送信後に自動で解除）。
- 下段のボタンで Ctrl+Alt+Del、Ctrl+Shift+Esc、Alt+Tab、Alt+F4、Win+L、Win+R を1クリックで送れます。
- パネル上部で US / JIS 配列とテンキーの表示を切り替えられます。どちらも次回以降も保持されます。
- 配列の切り替えはパネルの刻印と JIS 固有キー（半/全、¥、ろ、英数、無変換、変換、かな）の有無を変えるだけです。接続先 OS のキーボード設定も同じ配列にしてください。

## 構成

```
CV211 KVM.app（ユーザー権限）
 ├─ CV211KVM     Swift/AppKit。ログイン、セッション、映像デコード、入力
 │     │ TCP 127.0.0.1:<ランダムポート>
 └─ kvmbridge    USB ⇔ TCP トンネル（IOUSBHost、ユーザー権限）
       │ USB（ベンダー SCSI コマンド、PID 0x226D、configuration 2）
       ▼
     CV211（内部に KVM サーバー）
```

- **kvmbridge**（`bridge/kvmbridge.m`）：純正の `libUsbProxy*` の代わりです。接続時に `/Volumes/IKVMDISK` へ `USBTCPON.txt` を書き込みます。すると CV211 が USB につながり直し（PID 0x2285 → 0x226D）、macOS のどのドライバも結び付かないベンダー独自のインターフェースになるので、root 権限なしで開けます。デバイスのコマンド口（BOT エンドポイント）に、ベンダー SCSI コマンドで多重化フレームを送受信します。アプリが終了すると自動で終了します。
- **app/**
  - `Session.swift`：KN プロトコル（TLS 上の HTTP ログイン、セッションソケット、入力送信）
  - `Crypto.swift`：ログイン用の難読化（OBF）、RSA、独自 DES 変種、AES、RC4 チャネル暗号
  - `Aspeed.swift`：ASPEED AST2xxx の映像デコーダ
  - `Keymap.swift`：macOS のキーコード → PS/2 Set 2
  - `KeyboardPanel.swift`：仮想キーボード（US / JIS、テンキー）
  - `DeviceInfo.swift`：デバイスの機能リスト（マウスのホーム位置合わせ、ファームウェアバージョン、ビルド日）
  - `VirtualMedia.swift`：仮想メディアのメッセージ（raw sub 7）。プロトコルのメモは [docs/virtual-media.md](docs/virtual-media.md)
  - `main.swift`：画面、入力の取り込み、ブリッジの起動、`--snapshot` 自己診断
  - `en.lproj` / `ja.lproj`：UI 文字列の翻訳（英語の文字列がキー）とヘルプページ（`Help.html`）

### 実装上のメモ

- USB TCP モードは、純正の Mac 版クライアント（ファームウェア V1.0.081 同梱）が使っている方式です。書き込んだファイルはボリュームに残りません。
- デバイスの KVM サーバーが応答するのは USB configuration 2 のときだけです（純正 Mac 版と同じ）。終了時に configuration 1 に戻すと、デバイスはマスストレージのモード（PID 0x2285）に戻り、`IKVMDISK` ボリュームも戻ります。
- このデバイスは USB リセット後も IN 方向のデータトグルを初期化しないため、新しいセッションの最初の応答パケットが失われることがあります。`kvmbridge` はこれを検出して、コマンドを再送します。
- USB の認証情報は純正クライアントと同じ固定値（`administrator` / `password`）です。
- デバイスの TLS は自己署名証明書かつ古い暗号スイートです。通信経路は `127.0.0.1` → USB ケーブルに閉じているので、証明書の検証はしていません。

## 自己診断

```sh
"build/CV211 KVM.app/Contents/MacOS/CV211KVM" --snapshot /tmp/screen.png
"build/CV211 KVM.app/Contents/MacOS/CV211KVM" --snapshot /tmp/screen.png --autosync
"build/CV211 KVM.app/Contents/MacOS/CV211KVM" --snapshot /tmp/screen.png --mount image.iso
```

GUI を出さずに接続し、受信した映像を PNG に保存します。`--autosync` を付けると、自動調整を行ってから保存します。`--mount` を付けると、ISO を 20 秒間マウントし、接続先から届いた読み取り要求の数を表示します。ファームウェアバージョンは標準エラーに出力されます（例：`firmware: V1.0.077 build 20191230`）。

```sh
make test   # デバイス情報の解析と、仮想メディアのメッセージを確認するテスト
```

## トラブルシューティング

- **ログ**：`~/Library/Logs/CV211 KVM.log`（ブリッジ）
- **接続できない、タイトルに許可の案内が出る**：上記の「リムーバブルボリューム」の許可と、`IKVMDISK` ボリュームがマウントされていること（ファームウェア V1.0.081 以降）を確認してください。
- **映像が来ない、応答がない**：CV211 の USB を抜き差ししてから ⌘R で再接続してください。
- **映像がずれる、端が切れる**：⌘U（自動調整）を押してください。

## アンインストール

アプリを削除するだけです。ほかには何もインストールしません。

以前の版は root 権限の USB ヘルパーをインストールしていました。使っていた場合は削除してください。

```sh
sudo launchctl bootout system/io.github.tak-55.cv211.usbhelper
sudo rm -f /Library/PrivilegedHelperTools/io.github.tak-55.cv211.usbhelper /Library/LaunchDaemons/io.github.tak-55.cv211.usbhelper.plist
```

## 未対応

- 読み取り専用の ISO 以外の仮想メディア（書き込みできる IMG ファイル、フォルダ、USB 機器のリダイレクト）、録画など、純正クライアントのその他の機能
- 映像位置の手動調整：純正版と同じくビデオ要求の原点を変える方式で試しましたが、このデバイスでは画像が動かなかったため入れていません。

## 免責

非公式クライアントです。ATEN International Co., Ltd. とは関係がなく、同社の承認も受けていません。ATEN および CV211 は各社の商標です。

## ライセンス

[MIT License](LICENSE) で公開しています。

---

© tak-55
