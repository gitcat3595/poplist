# Cursor への依頼：POPLIST — タスク細分化 ＋ Apple らしいシンプルな見た目

> このファイルを Cursor のチャットにそのまま貼って使ってください。
> 仕様書の全文は `POPLIST仕様書_v3.md`（同じフォルダ／あとで GitHub に置く予定）です。分からない点は、勝手に機能を足さず、仕様書の該当箇所を指摘して聞いてください。

---

## リポジトリとブランチ

- リポジトリ：`gitcat3595/poplist`（main、最終コミット `d3a434ca`、2026-04-15）
- 作業場所：`ios/Poplist/`（SwiftUI、iOS 16.0+、Firebase Auth ＋ Firestore ＋ StoreKit 2）
- ブランチ：`poplist-v3-subtasks` を main から切る。直接 main には push しない。最後に main への PR を作る。

## やること（2つだけ）

### 1. タスク細分化

- 親タスク（喋ったままの 1つのやること）の下に、子タスク（細分タスク、2〜5 個の目安）をつけられるようにする。
- 子タスクは 1つ 1アクションの短い文にする。子タスクを 1つずつチェックでき、全部終わったら親タスクが自動で完了になる。子タスクが残っている親は、親だけのチェックでは終わらない。
- 細分化は 2 経路だけ：
  1. 喋った文の中の複数の行動を分ける（`ClassifierService` のローカル分割を拡張。「、」「〜して、」「あと」「それから」「まず」「次に」で区切る）。
  2. 親タスクの「細かくする」から、手で子タスクを追加・編集・削除・並べ替えする（これが中心）。
- 喋っていない手順を、アプリが勝手に作り出さないこと。
- API（`POST https://poplist.pages.dev/api/classify`）が使えるときは `decompose: true` を送り、返ってきた `subtasks` を子タスクに入れる。API が使えない場合はローカル分割＋手動追加にフォールバックし、エラーを出して止めないこと。

### 2. 見た目を Apple らしくシンプルに

- 標準の `List`（`.insetGrouped`）＋ `NavigationStack`（Large Title）に作り替える。Apple 純正の「リマインダー」に寄せる。
- 色つきカードをやめる。行に残すのはチェック、タスク名、子タスクの進捗（例：「2 / 4」）だけ。**ただしカテゴリ別の色（Work=青、Home=緑、Personal=紫、Other=オレンジ）は今のまま残す。色は変えない・消さない。**
- 画面下の 68pt の青い丸いマイクボタンをやめ、ツールバーに標準のマイクボタンを置く。
- ツールバーの「Try Pro」ボタンはメイン画面から外し、Pro は設定画面の中だけに出す。
- 削除・並べ替えは標準のスワイプアクション／編集モードにする。独自のドラッグ実装はやめる。
- カテゴリ色は今のまま。それ以外の色はシステムカラーに寄せ、フォントはシステムフォント。ダークモードはシステム任せ。色でソートする別プロダクト（写真カラーパレット）には手を加えない。

## データモデル

- `PopTask` に `parentId: String?`（子の場合、親の id。親は nil）と `order: Int` を追加する。
- 既存フィールド（`text`、`category`、`timing`、`isDone`、`userId`、`createdAt`）は消さない・名前を変えない（Firestore の既存データが読めなくなるため）。
- 子タスクも `PopTask` のドキュメントとして Firestore に保存する。新しいコレクションは作らない。
- `category`・`timing` は、子タスクには親と同じ値を入れる。

## 変えるファイル

| ファイル | 変更内容 |
|---|---|
| `ios/Poplist/Models/PopTask.swift` | `parentId`、`order` を追加。 |
| `ios/Poplist/Services/ClassifierService.swift` | ローカル分割の拡張、API に `decompose: true` を追加。 |
| `ios/Poplist/Services/FirestoreService.swift` | 親子つきの読み書き・並び順の保存・親の自動完了。 |
| `ios/Poplist/Views/TaskListView.swift` | 標準 `List` に作り替え。浮いた青いマイクボタンをやめ、ツールバーにマイクを置く。「Try Pro」を外す。 |
| `ios/Poplist/Views/TaskBubbleView.swift` | 色つきカードをやめ、標準の行にする（名前を `TaskRowView.swift` に変えてよい）。カテゴリ色は今のまま残す。 |
| `ios/Poplist/Views/VoiceInputView.swift` | 色・ボタンだけ標準に寄せる。流れは変えない。 |
| 新規：親の詳細画面（例：`TaskDetailView.swift`） | 子タスクの一覧・追加・編集・削除・並べ替え。標準の `List` で作る。 |
| `ios/Poplist/ja.lproj/Localizable.strings`、`en.lproj/Localizable.strings` | 「細かくする」「細かい手順を追加」などの文言を追加。 |

## 触らないもの

- `PoplistApp.swift`、`Authentication/`、`Services/ProStore.swift`、`Services/VoiceService.swift`、Pro・課金の中身、Web 版（`src/`、`public/`）。
- 新しいログイン方法、Pro の料金・仕組みの変更、Firestore のコレクション変更、カレンダー連携、通知、共有。

## 受け入れ条件

1. Xcode でビルドが通る。既存の Firebase Auth / Firestore / Pro の動きが壊れていない。
2. 喋って「部屋を片付けて、洗濯物を干す」と入れると、親タスクが 2つできる。
3. 親タスクを開いて「細かくする」から子タスクを 3つ追加でき、1つずつチェックできる。
4. 子タスクを全部チェックすると、親タスクが自動で完了になる。子タスクが残っている親は、親だけのチェックでは終わらない。
5. メイン画面に色つきカード・大きな青い丸ボタン・「Try Pro」が出ていない。標準の `List` で表示される。ただしカテゴリ色は今のまま残っている。
6. 削除・並べ替えが標準のスワイプ／編集モードでできる。
7. ダークモードで文字が読める。日本語・英語の表示が崩れていない。
8. 実機（iPhone）で動く。TestFlight に載せられる状態になっている。

## 進め方

1. まず `PopTask`＋`FirestoreService`＋`ClassifierService` のモデル・分割から作り、次に `TaskListView`／行の見た目を作る。見た目だけ先に作らない。
2. 小さくコミットする。
3. ビルドが通らない・実機で動かない場合は、そのままにせず、どこで止まっているかを報告する。
