# sns-multipost

きっかけ投稿（Fedibird [@hs9587](https://fedibird.com/@hs9587)）を検出し、
同一内容を複数の SNS へ自動投稿する Ruby 製ツール。

旧 [SNS_multi_post](https://github.com/hs9587/SNS_multi_post)（Ruby+Selenium 世代）の後継として、
「トリガ → ファイルキュー → 投稿実行」を分離した構成で作り直している。

## 動作環境

このツールはRuby製で、コマンド、Windowsタスクによる定期投稿、WEBrick監視サーバーの
すべてにRubyが必要。WindowsにはRubyが標準搭載されていないため、先にインストールする。

- Rubyの公式案内: [Rubyのインストール](https://www.ruby-lang.org/ja/documentation/installation/)
- Windows向けインストーラー: [RubyInstaller for Windows](https://rubyinstaller.org/downloads/)
- このリポジトリはWindows 11とRuby 3.3で運用・テストしている
- Windowsでは、通常はRubyInstallerの64ビット版Ruby+Devkitを使い、インストール後に
  `ruby --version` と `bundle --version` を確認する
- リポジトリを取得したら `bundle install` で、WEBrick、Ferrum、テスト用ライブラリを導入する
- Blogger / mixi / mixi2 / Jotter.meのブラウザ経路にはGoogle Chromeも必要

Windows以外でもAPI部分はRubyで動作し得るが、専用Chrome操作とWindowsタスクスケジューラを
含む現在の実運用・確認対象はWindows 11である。

## 主な要件

- 入口は Fedibird。きっかけ投稿がそのまま Fedibird 投稿を兼ねる
- 本文と手書きハッシュタグはそのまま展開する
- 画像は先頭から各 SNS の枚数・サイズ上限に合わせる
- 1 ジョブを「1 SNS × 1 投稿」とし、成功は `done/`、失敗は `failed/` に残す
- Bloggerなどタイトル欄のある投稿先には、本文から辞書でタイトルを導出する
- 認証情報とブラウザ状態は Git に入れない
- 基本実装は Ruby。ブラウザ操作ライブラリは対象サービスごとの実証結果で決める

## 現在の状態（2026-12-22）

- Fedibird監視、ファイルキュー、投稿実行、失敗ジョブの再試行からなる基盤は実装・運用確認済み
- Fedibird / Bluesky / Tumblr / Threads はAPIによる実投稿を確認済み
- Bloggerは本文のAPI投稿と、専用Chromeによる内部画像ストア保存を組み合わせた画像付き実投稿を確認済み
- mixi2ポスト、mixiつぶやき、Jotter.me公開テキスト／単画像投稿は専用Chromeによる実投稿を確認済み
- Jotter.meは専用Browser IDの継続、DEN残高読取り、手動振替の画面保持、未検証DENの検証要求を確認済み
- Jotter.meの画像ジョブを `targets.watch` から作成して公開確認済み。新規投稿の別ブラウザへの反映は遅れる場合がある
- Threadsはテキスト、単画像、複数画像カルーセルをAPIで実投稿確認済み
- 現在のThreads実運用は、画像付き投稿をInstagramから、テキストだけの投稿をFacebookから波及させる。Threads API投稿は波及停止時の予備・明示的なテスト経路として維持する
- Tumblrの短命トークンとローテーション型refresh tokenは自動更新・永続化済み
- Windowsタスクスケジューラによる `watch` → `run_queue` の定期実行は稼働実績あり。`bin/task_run` が両方の終了コードを記録し、`bin/task` で状態確認、登録・解除、有効化・一時停止ができる
- 投稿結果はバッチの終了を待たず、ジョブごとに時刻・ファイル名付きで出力する。手動実行では端末、定期実行では `logs/cron.log` で確認できる
- `bin/task en` / `bin/task dis` は、それぞれ `enable` / `disable` の短縮名として利用できる
- `bin/task` は最後に記録した定期実行異常とdone最新時刻以降のfailedを表示し、`bin/failed_jobs` では古い保留分を含む履歴をページ指定して確認できる
- Jotter.meの送信前に起きた安全に再試行できる一時障害は、ジョブを30分後まで保留して定期実行で1回だけ自動再試行する。`bin/task` は待機中のジョブと再試行予定時刻を表示し、2回目も失敗した場合は `failed/` へ移す
- WEBrickによる読み取り専用監視サーバーを実装済み。家庭内LANまたは既存VPN上の別端末から、投稿スケジューラ、直近の実行結果、未処理failed、監視サーバー自身の状態を確認できる
- 監視サーバーは状態収集を別プロセスへ分離し、収集が遅延・停止してもHTTP受付を巻き込まない。`bin/health` で手動起動・停止と常時起動用Windowsタスクの登録・解除ができる
- API通信は接続・読取り・書込みの時間上限を共通化し、安全に未送信と判断できる接続失敗と冪等な取得処理だけを自動再試行する
- API応答待ち切れやブラウザ送信後の確認失敗は「投稿結果不明」として再試行を止め、投稿先の確認後に明示的に再試行または投稿済み解決を選べる
- `watch` / `post` / `run_queue` / `retry` は共通ロックで直列化し、ジョブJSONと監視基準は一時ファイルから原子的に確定する。監視途中の停止後は同じバッチを再開し、完成済み投稿先のジョブを重複作成しない
- mixi / mixi2 / Jotter.meは、画面要素の再取得、画像処理待ち、ログイン中アカウントと投稿個別画面の確認を強化済み。mixiは送信前の画像入力要素を再取得できない場合、投稿フォーム全体を再構築する
- Jotter.meの復元再試行時は、終了しなかった専用Chromeのプロセスツリーを停止して、同じプロファイルの多重起動と残存タブを防ぐ。Chromeのデバッグ接続は1回30秒、同じ実行内で最大4回起動し直し、失敗時はプロセス生存中か終了コード付きかを記録する
- `jotter_wallet_hold` の手動保持中もFedibird監視とJotter以外の投稿は継続し、Jotter投稿だけを専用Chromeの競合がなくなるまで保留する
- `bin/task en --jotter-hold` で、その有効期間だけJotterウォレットを常駐できる。監視中はウォレットを保持し、Jotter投稿時だけ自動停止して投稿後に再開する
- `bin/cleanup --dry-run` で削除候補を確認し、同じ条件の `--apply` で保護対象を残した清掃を実行できる
- タイトル導出は、辞書に一致しない場合も先頭範囲内の句読点・空白で自然に切る
- XはOAuth 1.0a認証まで確認済み。API課金は行わず、Web画面の自動操作も公式ルール上行わない

テストは `bundle exec rake test` で実行する。

## 投稿先

| SNS | 状態 | 手段・留意点 |
|-----|------|--------------|
| Fedibird | 稼働 | API。きっかけ投稿兼用。手動投入時は投稿先にもなる |
| Bluesky | 稼働 | AT Protocol。画像対応 |
| Tumblr | 稼働 | OAuth2 API。トークン自動更新、画像対応 |
| Threads | 実装済み・予備経路 | 公式API。通常運用は画像付きをInstagram、テキストだけをFacebookから波及。APIはテキスト・単画像・複数画像を実投稿確認済み |
| Blogger | 稼働 | 混合方式。本文はGoogle OAuth2 API、画像だけ専用ChromeでBlogger内部ストアへ保存 |
| mixi | 稼働 | 専用Chrome。つぶやき、本文150文字・画像1枚 |
| mixi2 | 稼働 | 専用Chrome。本文150文字・画像4枚。投稿確認はログイン中の本人プロフィールに限定 |
| Jotter.me | 稼働 | 専用Chrome。公開テキストと先頭画像1枚。画像はBrowser IDと利用可能DENを事前確認 |
| X | APIコード保管・自動投稿保留 | APIは課金せず、公式ルールが禁じるWeb画面の自動操作も行わない |
| Instagram | 手動引き渡し予定 | 非公開個人アカウントを維持。プロアカウント化とブラウザ自動化は行わない |
| Facebook | 手動引き渡し予定 | 個人プロフィールは公式投稿APIの対象外。ブラウザ自動化は行わない |

## 使い方

全コマンドで `-h` / `--help` を利用できる。オプション、引数、実投稿に関する注意は
各コマンドのヘルプで確認する。

    ruby bin/watch --help
    ruby bin/post --help
    ruby bin/run_queue --help
    ruby bin/task --help
    ruby bin/failed_jobs --help

典型的な使い方は次の3通り。

1. `targets.post` の投稿先へ「おはようございます」を投稿する

       ruby bin/post
       ruby bin/run_queue

2. `targets.post` のうちローカル画像対応の投稿先へ、本文と画像を投稿する

       ruby bin/post --image photo.jpg "本文"
       ruby bin/run_queue

3. Fedibirdの新着を検出し、`targets.watch` の投稿先へ展開する

       ruby bin/watch
       ruby bin/run_queue

3番目はWindowsタスクスケジューラで定期実行できる。常時稼働の設定は [SETUP.md](SETUP.md) を参照。

投稿先の限定、監視基準の調整、失敗ジョブの再試行などは各コマンドのヘルプで確認する。

    ruby bin/post --target jotter "本文"
    ruby bin/watch --sync-only
    ruby bin/watch --rewind 1
    ruby bin/retry failed/x.json
    ruby bin/failed_jobs --all --offset 3 --limit 3
    ruby bin/dryrun_titles 200
    ruby bin/threads_auth --help
    ruby bin/browser_login blogger
    ruby bin/mixi_smoke
    ruby bin/mixi2_smoke
    ruby bin/jotter_smoke
    ruby bin/jotter_wallet_smoke
    ruby bin/jotter_wallet_hold
    ruby bin/jotter_wallet_verify
    ruby bin/whoami

設定構造は `config.sample.yml` を参照し、実際の秘密値は Git 管理外の `config.yml` に利用者本人が記入する。
投稿先は `targets.watch`（Fedibird新着からの展開）と `targets.post`（`bin/post` の手動投入）へ
別々に列挙するため、入口ごとに投稿先を選べる。
`bin/post` からFedibirdへ投稿した場合は、成功した投稿IDを `state/self_posted.txt` に記録する。
次の `watch` はその投稿を自己投稿として除外し、他SNSへ重複展開せずに監視基準だけ先へ進める。
`watch` は「最近の投稿をほかのSNSへ展開する」用途とし、1回につき最新40件までを取得する。
停止中などに未取得投稿が40件を超えた場合は、新しい40件を対象にして、それより古い投稿は
取り込まない。全履歴の欠落なき同期は目的とせず、ページングは実装しない。
デバッグや再処理では `bin/watch --rewind 1` で監視基準だけを1件戻し、次の通常 `bin/watch` で
直近投稿を再検出できる。巻き戻し操作自体はキュー作成・画像取得・投稿を行わず、通常の除外規則は維持する。
したがって `bin/post` 由来の自己投稿や返信は、巻き戻しても再配信されない。失敗ジョブの再実行には
監視基準を戻さず `bin/retry` を使う。

送信後の応答待ち切れなど、投稿済みか判断できない失敗には `failed/` の一覧で
`[投稿結果不明]` と表示する。このジョブは通常の `retry` では再投稿しない。投稿先を確認し、
未投稿なら再試行、投稿済みなら再投稿せず解決する。

    ruby bin/retry --confirm-not-posted failed/x.json
    ruby bin/retry --confirm-posted failed/x.json

ローカル画像を投稿可能な全投稿先へ手動展開する場合、`--image` は `targets.post` のうち
Fedibird / Bluesky / Tumblr / Blogger / mixi / mixi2 / Jotterのジョブを作る。
ThreadsはMetaが取得できる公開画像URLを必要とするため、
Fedibird投稿後に `--from-fedibird-latest` でThreadsジョブを追加する。

    ruby bin/post --image photo.jpg "本文"
    ruby bin/run_queue
    ruby bin/post --target threads --from-fedibird-latest
    ruby bin/run_queue

`--from-fedibird-latest` は選択したFedibird投稿URLと画像枚数を表示し、最新投稿に画像がなければ
ジョブを作らない。Bloggerを明示的に選んだ場合はFedibird画像を一度ローカルへ取得し、専用Chromeで
`blogger.googleusercontent.com` へ保存してから本文へ埋め込む。
Threadsは投稿時にMetaが公開URLから画像を取得する。2026-08-11にこの経路でThreadsと
Bloggerの単画像投稿を実地確認した。通常運用では、Threadsの画像付き投稿はInstagramから、
テキストだけの投稿はFacebookから波及させる。このAPI経路は波及が使えない場合の予備、および
明示的なテスト用として維持する。2026-09-06にはFedibirdの静止画像2枚からカルーセル投稿し、
Threads上で1件の投稿に2枚表示されることを実地確認した。テスト投稿は確認後に削除した。

Jotterは複数画像を指定しても先頭1枚だけを使う。画像選択後に画面が示す必要DENを読み、
利用可能DENが足りる場合だけ投稿する。利用可能分が時間経過で未検証へ戻ることがあるため、
画像投稿開始時に利用可能額が90 DEN未満で、未検証分を含めれば足りる場合は自動で検証要求する。
「要更新」に十分なDENがある場合はすぐ振替を勧めず、`jotter_wallet_hold` で専用Chromeを開いて
マイニングが一区切りつき利用可能へ更新されるのを待つ。定期実行自体は長時間待たず、内訳と
手動対応を示してジョブを `failed/` に残す。
`jotter_wallet_hold` の手動保持中もFedibird監視とJotter以外の投稿は継続する。Jotterジョブは専用Chromeを
同時使用せずキューに残り、Enterでholdを終えた後の実行で処理される。
常時保持する場合は `ruby bin/task en --jotter-hold` を使う。Jotterジョブが処理対象になった時だけholdを
協調停止し、投稿完了後（失敗時を含む）に再開する。30分後の自動再試行待ちの間もholdは継続し、
再試行時刻になってから一度停止する。`task dis` は常駐holdも停止して指定を解除する。
次に有効化する際も常駐させる場合は、改めて `ruby bin/task en --jotter-hold` と指定する。
常駐させないことを明示する場合は `ruby bin/task en --no-jotter-hold` を指定できる。
常駐hold中はウォレットの表示先を定期的に確認する。休止からの復帰などで別画面に変わった場合は同じタブで開き直し、
専用Chromeに接続できない場合は残存プロセスの終了を確認してから1回だけ起動し直す。
再起動後に本人確認まで進めない場合は、Chromeを再起動せず同じタブでセーブポイントから1回だけやり直す。
ウォレットを開き直せない場合は、タブを増やさないため自動再起動を停止する。
原因を解消した後、`ruby bin/task en --jotter-hold` を明示して再起動する。
別ブラウザから専用Chromeへまとめて振り替える場合は `jotter_wallet_hold`、明示的に検証する場合は
`jotter_wallet_verify` を使う。詳細は
[Jotter画像投稿とDEN運用](docs/specs/2026-08-15-jotter-image-den.md) を参照。
`dry_run: true` でもキューは `done/` へ移るため、本番投稿用ジョブの事前確認には使わないこと。

### 読み取り専用の状態確認サーバー（任意）

別のPCやスマートフォンから、このPCと定期投稿タスクが動いているか確認するため、WEBrickによる
小さな読み取り専用サーバーを任意で起動できる。投稿、retry、タスク切替、任意ファイル取得は行わず、
`config.yml`、認証情報、投稿本文、画像を読み取り・表示しない。

    ruby bin/health start home
    ruby bin/health start nebula
    ruby bin/health start 192.168.1.20
    ruby bin/health stop

既定ポートは8765。`home`（`lan`も同義）は既定経路を持つプライベートLAN、`nebula` は既存の
Nebulaアダプターを起動時に探索する。IP直指定は、このPCに実際に割り当てられたIPv4だけを許可する。
`0.0.0.0` は許可しない。Nebulaは任意の対応例であり、インストール、証明書、lighthouse設定は
sns-multipostの範囲外。他のVPNも割当済みIPの直接指定で利用できる。

常時起動する場合は、投稿タスクとは別の `sns-multipost-health` Windowsタスクを登録する。

    ruby bin/health register nebula
    ruby bin/health
    ruby bin/health unregister

状態ページは `/`、JSONは `/health.json`。Windowsファイアウォールは自動変更しない。
家庭内LANまたは既存VPN内だけで利用し、ルーターのポート転送などでインターネットへ直接公開しない。
詳しい設計と安全上の境界は
[読み取り専用状態確認サーバー](docs/specs/2026-09-26-health-server.md) を参照。

## ロードマップ

1. X / Instagram / Facebook向け手動引き渡しを含む残件の順番を再検討する
2. `cleanup --dry-run` の増加傾向を見ながら、30日の保持期間が適切か運用で確認する

従来のBlogger公開記事では画像URLが公開後も `s3.fedibird.com` のままで、Blogger側へ自動複製
されなかった。このため、現在はBlogger API投稿の前に専用Chromeで内部画像ストアへ保存する。
Threadsの通常運用は、画像付き投稿をInstagram、テキストだけの投稿をFacebookから波及させる。

Blogger編集画面の「パソコンからアップロード」を自動操作する小規模実証では、ローカルPNGを
`blogger.googleusercontent.com` へ保存し、Chromeを閉じた後も下書きで表示できた。
表示用URLの `/s320/` を `/s0/` に変更した元サイズURLも、認証なしでHTTP 200を確認した。
詳細と再現手順は `docs/specs/2026-08-11-blogger-image-store.md` を参照。

通常投稿ではAPIで非公開の一時下書きを作り、画像URL取得後にその下書きをAPIで削除する。
取得済みURLは `state/blogger_image_store.json` に保存し、再試行時の重複アップロードを抑える。
画像付き投稿の前に一度 `ruby bin/browser_login blogger` を実行して専用Chromeへログインしておく。

## 保存容量と清掃

ブラウザ投稿の失敗時は、原因調査用に表示中の画面を `failed/<ジョブ名>.png` へ保存する。
成功時には保存せず、スクリーンショット、ジョブ、画像、ChromeプロファイルはいずれもGit管理外とする。

開発中は機能の節目に `queue/`、`done/`、`failed/`、`state/media/`、`state/browser/`、`logs/` の
ファイル数と容量を確認する。実稼働後は増加傾向を見て保持日数と容量上限を決め、古い成功ジョブ、
参照されなくなった画像、失敗スクリーンショット、Chromeキャッシュの順にローテーションを検討する。
失敗ジョブ本体は、再実行や原因調査が済むまで自動削除しない。

削除候補は、まず読取り専用の次のコマンドで確認する。既定では30日以上経過した完了ジョブ、
未処理ジョブから参照されない画像、対応JSONのない失敗スクリーンショットと、再生成可能な
Chromeキャッシュを分類する。JotterのIndexedDBを含むログイン・ウォレット関連状態は保護する。

    ruby bin/cleanup --dry-run

表示対象の日数と各分類の表示件数は `--days N`、`--limit N` で変更できる。確認したのと同じ
`--days` を指定して `ruby bin/cleanup --apply --days N` を実行すると、Chromeキャッシュ以外の候補を
削除する。再生成可能なChromeキャッシュも削除する場合は、専用Chromeをすべて閉じてから
`--include-browser-cache` を追加する。`failed/*.json` と参照中画像、Cookie、Local Storage、IndexedDB、
Service Worker、ログイン情報はどちらの実行でも削除しない。

設計の原点は [docs/specs/2026-07-19-sns-multipost-design.md](docs/specs/2026-07-19-sns-multipost-design.md)、
API投稿先の実装記録は [docs/specs/2026-07-20-sns-multipost-phase2-design.md](docs/specs/2026-07-20-sns-multipost-phase2-design.md)、
Threads APIは [docs/specs/2026-08-06-threads-api.md](docs/specs/2026-08-06-threads-api.md)、
ブラウザ投稿先の調査状況は [docs/specs/2026-08-09-phase3-browser.md](docs/specs/2026-08-09-phase3-browser.md)、
Jotter画像とDEN運用は [docs/specs/2026-08-15-jotter-image-den.md](docs/specs/2026-08-15-jotter-image-den.md)、
API通信の安全な再試行は [docs/specs/2026-09-06-http-reliability.md](docs/specs/2026-09-06-http-reliability.md)、
投稿結果不明時の重複防止は [docs/specs/2026-09-06-delivery-unknown.md](docs/specs/2026-09-06-delivery-unknown.md)、
監視・キュー書込みの安全化は [docs/specs/2026-09-06-queue-write-safety.md](docs/specs/2026-09-06-queue-write-safety.md)、
清掃候補の安全な確認は [docs/specs/2026-09-06-cleanup-dry-run.md](docs/specs/2026-09-06-cleanup-dry-run.md)、
トークン取得と常駐運用は [SETUP.md](SETUP.md) を参照。
