# APIクライアントからのアクセス方法

## ベースURL

```
http://localhost:3000
```

## 共通仕様

- リクエスト/レスポンスとも `Content-Type: application/fhir+json` を使用してください
  （サーバーはリクエストボディを raw JSON として解釈するため、`application/json` でも動作します）
- 正常応答のリソースには `meta.versionId` / `meta.lastUpdated` / `meta.profile` が自動付与されます
  （後述の「`meta` の扱い」も参照）
- 正常応答には `ETag: W/"{versionId}"` ヘッダーが付与されます
- 作成成功時は `Location: {baseUrl}/{ResourceType}/{id}/_history/{versionId}` ヘッダーが付与されます
- すべてのエラー応答は `OperationOutcome` リソース（`application/fhir+json`）で返されます

### `meta` の扱い

`meta` の子要素は「サーバー所有」と「クライアント所有」に分かれます。

| 要素 | 扱い |
|---|---|
| `meta.versionId` / `meta.lastUpdated` | サーバーが採番。書き込み時のクライアント指定値は破棄 |
| `meta.profile` | 既定のプロファイルは `Fhir::ResourceRegistry` から導出し、レンダリング時に付与。保存はしない（プロファイル URL の変更が過去バージョンにも即座に反映される）。例外は**派生プロファイルの宣言**で、書き込み時に `meta.profile` へ書かれた登録済みの派生プロファイル（下記「プロファイルの選択」）だけは保存され、既定の代わりに返ります。それ以外の URL は破棄 |
| `meta.tag` | **クライアント所有。保存され、read / vread / 検索 / `_history` / Bundle / `$export` のいずれでもそのまま返ります** |
| `meta.security` / `meta.source` | 破棄。アクセス制御に関わるラベルを書き込み側が設定できるべきではないため |

`meta.tag` を保存するのは、FHIR で唯一クライアントが著作するコンテンツとしての meta 子要素であり、
JASPEHR の提出指定（`JSP_QResponse_Submission`）・仮名化指定のようにリソースの一部として意味を持つためです。

```bash
curl -i -X POST http://localhost:3000/Questionnaire \
  -H 'Content-Type: application/fhir+json' \
  -d '{ "resourceType": "Questionnaire", "meta": { "tag": [
          { "system": "http://jaspehr.jp/fhir/CodeSystem/JSP_QResponse_Submission_CS", "code": "submission" }
        ] }, "version": "1.0.0", "name": "ExampleQ", "title": "問診票", "status": "active",
        "subjectType": ["Patient"], "item": [{ "linkId": "q1", "type": "string" }] }'
```

更新（PUT / PATCH）でも `meta.tag` は送られた内容で置き換わります。タグを残したい場合は更新ボディにも
含めてください（送らなければ消えます）。

> `_summary` / `_elements` を使った検索結果には、内容が部分的であることを示す `SUBSETTED` タグが
> レンダリング時に付きます。このタグはサーバー生成のため、その結果をそのまま書き戻しても保存されません。

`meta.tag` は全リソース型で `_tag` 検索パラメータ（token 型）から引けます。`system|code` / `code` のみ /
`system|` の各形式と、`:not`・`:missing`、チェーン検索・`_has` の末尾（`subject:Patient._tag=...`）に
対応します。並べ替え（`_sort=_tag`）はできません。サーバー生成の `SUBSETTED` は保存されないので検索にも
掛かりません。`meta.profile` / `meta.security` は保存しないため、`_profile` / `_security` は未対応です。

```bash
curl -s 'http://localhost:3000/Questionnaire?_tag=http://jaspehr.jp/fhir/CodeSystem/JSP_QResponse_Submission_CS|submission'
```

### `_summary` / `_elements`

| 指定 | 返る内容 |
|---|---|
| `_summary=true` | FHIR R4 の基底定義で `isSummary` とされた要素だけ。バックボーン要素の中も同じ基準で絞ります（例: `Observation.component` は `code` と `value[x]` のみ） |
| `_summary=text` | `resourceType` / `id` / `meta` / `text` |
| `_summary=data` | `text` 以外のすべて |
| `_summary=count` | 件数のみ（`entry` なし） |
| `_elements=a,b` | `resourceType` / `id` / `meta` と、指定したトップレベル要素（`_summary` と併用した場合は `_summary` が優先） |

`_summary=true` は `_include` / `_revinclude` で添えたリソースにも、それぞれの型の基準で掛かります。
`isSummary` は基底定義のもので、JP Core の拡張（ルート直下の `extension`）は要約に含まれません。
要素の表は `vendor/fhir_r4/summary_elements.json` に同梱しており、`Fhir::ResourceRegistry` に
リソース型を追加したときは `bin/rails fhir_r4:vendor_summary fhir_r4:vendor_structure` で再生成してコミットしてください
（FHIR R4 コアパッケージをダウンロードします。ランタイムはネットワークアクセスをしません）。

| HTTPステータス | 意味 |
|---|---|
| 200 | 参照・更新・検索成功 |
| 201 | 作成成功 |
| 204 | 削除成功 |
| 304 | 未変更（条件付き read: `If-None-Match` / `If-Modified-Since`） |
| 400 | JSON不正 / `resourceType` 不一致 / 未対応の修飾子・読めない検索値 |
| 401 | Bearer トークン欠落・無効・期限切れ（認証有効時） |
| 403 | トークンのスコープ不足（認証有効時） |
| 404 | リソースが存在しない |
| 410 | リソースは削除済み（Gone） |
| 412 | `If-Match` のバージョン不一致（楽観的排他制御） |
| 422 | バリデーションエラー（FHIR の JSON 構造になっていない・必須項目欠落・値セット不正など） |

## 認証（SMART Backend Services）

デフォルトでは認証なしで動作します。環境変数 `FHIR_AUTH_ENABLED=true` を設定すると、
すべての FHIR エンドポイントで Bearer トークン（OAuth2 client_credentials）が必須になります。
`/metadata`・`/.well-known/smart-configuration`・`/oauth/token` は常に公開です。

```bash
# 1. クライアント登録（client_secret は一度しか表示されません）
bin/rails "fhir:register_client[my-mcp-server,system/*.read]"

# 2. トークン取得
curl -s -X POST http://localhost:3000/oauth/token \
  -d grant_type=client_credentials \
  -d client_id={client_id} -d client_secret={client_secret}

# 3. アクセストークンを付けて API を呼び出し
curl -s http://localhost:3000/Patient -H "Authorization: Bearer {access_token}"
```

スコープは SMART の system 形式（`system/*.read` / `system/Patient.write` / `system/*.*` など）で、
リソース型 × read/write 単位でアクセスを制御します。トークンの有効期限は 1 時間です。
許可していない型は間接的にも読めません（`user/`・`patient/` でも同じ）。`$everything` と `_include` / `_revinclude` は
その型を結果から除き、チェーン検索・`_has`・条件付き参照は 403 になります。

クライアント認証は共有シークレット（client_secret_basic / client_secret_post）に加え、
SMART 標準の **private_key_jwt**（RS384 / ES384 署名の JWT クライアントアサーション）に対応しています。
非対称鍵クライアントは JWKS ファイルを指定して登録します（シークレットは発行されません）:

```bash
bin/rails "fhir:register_client[my-mcp-server,system/*.read,path/to/jwks.json]"

# トークン取得（クライアントは秘密鍵で署名した JWT を提示）
curl -s -X POST http://localhost:3000/oauth/token \
  -d grant_type=client_credentials \
  -d client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer \
  -d client_assertion={signed_jwt}
```

アサーションの要件（iss=sub=client_id、aud=トークンエンドポイント URL、exp は 5 分以内、jti 必須）を検証し、
使用済み jti は exp まで記録してリプレイを防止します。

## 認証（SMART standalone patient launch）

患者向けアプリの対話型フロー（authorization_code + PKCE S256 必須）にも対応しています。
ブラウザで `/oauth/authorize` → ログイン → 同意 → 認可コード → トークン交換の順に進み、
発行されたトークンは本人の患者コンパートメント内の読み取りに限定されます
（スコープは `patient/*.read` / `patient/Observation.read` 形式のみ）。

```bash
# クライアント登録（public = シークレットなし、PKCEのみ）
bin/rails "fhir:register_launch_client[my-app,https://app.example/callback,patient/*.read offline_access,public]"

# 患者アカウント登録（既存の Patient に紐付け）
bin/rails "fhir:register_user[patient@example.com,{patient_id},山田太郎]"
```

**リフレッシュトークン**: スコープに `offline_access`（30日）または `online_access`（12時間）を
含めて同意を得ると、トークンレスポンスに `refresh_token` が含まれます。
`grant_type=refresh_token` で新しいアクセストークンを取得でき、リフレッシュトークンは
使用のたびにローテーション（旧トークンは失効し新トークンに置き換え）されます。
使用済みリフレッシュトークンの再提示は漏えいとみなし、同一グラント由来の全トークンを失効させます。

```bash
curl -s -X POST http://localhost:3000/oauth/token \
  -d grant_type=refresh_token \
  -d refresh_token={refresh_token} -d client_id={client_id}
```

`POST /oauth/revoke` にリフレッシュトークンを渡すとグラント全体（アクセストークン含む）が失効します。

**OpenID Connect（ユーザー識別）**: スコープに `openid` を含めて同意を得ると、
トークンレスポンスに `id_token`（RS384 署名の JWT）が含まれます。
`sub`（ログインユーザーの安定 ID）を持ち、`fhirUser` / `profile` スコープを併せて要求すると
`fhirUser` クレーム（`{base_url}/Patient/{id}` の絶対 URL）が付与されます。
認可リクエストで `nonce` を渡すと id_token にそのまま反映されます。
アプリは `GET /.well-known/jwks.json` で公開鍵を取得して署名を検証できます
（discovery の `issuer` / `jwks_uri` / `id_token_signing_alg_values_supported` を参照）。

> **本番運用の注意**: id_token の署名鍵は環境変数 `OIDC_SIGNING_KEY`（RSA 秘密鍵 PEM）で固定してください。
> 未設定だとプロセス起動ごとに一時鍵が生成され、複数インスタンスや再起動をまたいだ id_token の検証が失敗します
> （`openid` を使わない構成では不要）。

## 認証（SMART EHR launch）

電子カルテ（fhir-client）から、開いている患者・受診とログイン中の医療者の文脈つきで外部アプリを起動する
フローです（SMART App Launch 2.2 の EHR launch）。医療者のアカウントはこのサーバーに無く、身元は
EHR が管理 API で保証します。アプリ側の手順は standalone と同じ `authorization_code` + PKCE です。

1. EHR が `POST /admin/launch_contexts`（管理トークン）で起動文脈を発行する

   ```bash
   curl -s -X POST http://localhost:3000/admin/launch_contexts \
     -H "X-FHIR-Admin-Token: $ADMIN" -H "Content-Type: application/json" \
     -d '{"client_id":"{client_id}","patient_id":"{patient_id}","encounter_id":"{encounter_id}",
          "practitioner_id":"{practitioner_id}","need_patient_banner":false,"issued_by":"fhir-client"}'
   # => {"launch":"<64 hex>","expires_in":300,...}
   ```

   クライアントは `launch` スコープを登録した launch クライアント（`user/` または `patient/`）に限ります。
   患者・医療者・受診の実在と、受診がその患者のものであることを確認し、違えば 422 を返します。
   トークンは 5 分・単回で、発行したクライアントにしか使えません。
2. EHR はアプリの起動 URL に `?iss={FHIR base URL}&launch={launch}` を添えて開く
3. アプリは `GET /oauth/authorize` に `launch={launch}`・`aud={iss}`・`scope=launch openid fhirUser user/*.read ...` を付けて遷移する。
   サーバーは `aud` が自分の base URL と一致すること、`launch` スコープがあること、スコープが登録の範囲内であること、
   起動文脈が有効・未使用・同じクライアントのものであることを確かめ、**ログイン・同意画面を出さずに**認可コードを付けて
   `redirect_uri` へ 302 する（セッション Cookie も使わないので、iframe の中で動く）。`offline_access` は EHR launch では
   `invalid_scope`（`online_access` は可）。
4. トークン応答には `patient`・`encounter`・`need_patient_banner`(発行時に `app_context` を渡していれば `appContext` も。
   CDS Hooks のカードのリンクが使う)と、`openid` を含めれば `id_token`
   （`sub` = `Practitioner/{id}`、`fhirUser` = `{base_url}/Practitioner/{id}`）が入ります。refresh でも文脈を引き継ぎます。

**CDS Hooks の `fhirAuthorization`(委任トークン)**: CDS サービスは `user/` スコープだけを持ちリダイレクト URI の無い
OAuth クライアント(委任クライアント、`kind: "delegated"`)として登録します。トークン窓口は使えず、EHR が hook を呼ぶ直前に
`POST /admin/delegated_tokens {client_id, practitioner_id, patient_id?}`(管理トークン)で発行したトークンを受け取ります。
応答は CDS Hooks 2.0 の `fhirAuthorization` の形(`access_token` `token_type: "Bearer"` `expires_in: 300` `scope` `subject`=client_id `patient`)で、
スコープは登録スコープの読み取りだけ(`user/X.read`)、寿命は 5 分。監査には医療者(`agent.who.reference`)とサービス(client)が残ります。

**`user/` スコープ**: 医療者の権限で、患者コンパートメントには閉じません（施設内の全患者）。書き込みは
`user/Observation.cud` のように登録したときだけ。`GET /_history`・`GET /AuditEvent`・`$export` は `system/` 専用のままです。
`patient/` と `user/` を同じクライアントに混ぜることはできず、launch クライアントは `client_credentials` を使えません。
監査（`AuditEvent`）には `agent.who.identifier`（アプリ）に加えて `agent.who.reference`（`Practitioner/{id}`）が入ります。

**CORS**: ブラウザ上の public client が直接呼ぶ `POST /oauth/token`・`/oauth/revoke`・`/.well-known/*`・`/metadata`・
FHIR API は全オリジンに開いています（Bearer だけで守られ Cookie を使わないため）。`/oauth/authorize|login|consent`・
`/admin/*`・`/oauth/introspect` は対象外です。

discovery（`/.well-known/smart-configuration`）は `launch-ehr` `context-ehr-patient` `context-ehr-encounter`
`permission-user` `context-banner` を宣言します。

## 管理 API（OAuth クライアントの登録・削除）

クライアントの払い出しは上記の rake タスクでも行えますが、UI や運用ツールから扱えるように
HTTP の管理 API も用意しています。**環境変数 `FHIR_ADMIN_TOKEN` を設定したときだけ有効**で、
未設定なら常に `503 admin_api_disabled` を返します（fail closed）。

認証は FHIR のスコープではなく、この専用共有トークン 1 本です。`system/*.*` を持つクライアントが
自分の権限を作り直せてしまうため、あえてスコープ体系から切り離しています。
`FHIR_AUTH_ENABLED` の値には一切依存しません（認証 OFF の開発サーバーでも管理 API は閉じたまま）。

```bash
export ADMIN=$(openssl rand -hex 32)   # 32バイト未満は本番で起動エラーになる

# 一覧（client_secret は絶対に返りません）
curl -s http://localhost:3000/admin/oauth_clients -H "X-FHIR-Admin-Token: $ADMIN"

# バックエンド連携クライアントの登録（client_secret はこのレスポンスにのみ現れます）
curl -s -X POST http://localhost:3000/admin/oauth_clients \
  -H "X-FHIR-Admin-Token: $ADMIN" -H "Content-Type: application/json" \
  -d '{"name":"my-mcp-server","scopes":["system/Patient.read"]}'

# 対話型 launch クライアントの登録（public = シークレットなし、PKCEのみ）
curl -s -X POST http://localhost:3000/admin/oauth_clients \
  -H "X-FHIR-Admin-Token: $ADMIN" -H "Content-Type: application/json" \
  -d '{"name":"my-app","scopes":["patient/*.read","offline_access"],
       "redirect_uris":["https://app.example/callback"],"client_type":"public"}'

# 削除（発行済みトークン・認可コードも同時に消え、消した件数が返ります）
curl -s -X DELETE http://localhost:3000/admin/oauth_clients/{client_id} \
  -H "X-FHIR-Admin-Token: $ADMIN"

# UI 用のスコープ選択肢（対応リソース型と日本語ラベル）
curl -s http://localhost:3000/admin/scopes -H "X-FHIR-Admin-Token: $ADMIN"

# EHR launch の起動文脈の発行（上の「認証（SMART EHR launch）」）
curl -s -X POST http://localhost:3000/admin/launch_contexts -H "X-FHIR-Admin-Token: $ADMIN" ...
```

`Authorization: Bearer {token}` でも同じトークンを渡せます。エラーは FHIR の OperationOutcome ではなく
プレーンな JSON（検証エラーは `{"errors":[...]}` + 422、単一コードは `{"error":...,"error_description":...}`）です。
管理操作は `AuditEvent` に記録されます（`agent.who.display` が `admin-api`、
共有トークンには身元がないため `client_id` は付きません）。

> **注意**: ブラウザから直接叩く想定ではありません。このサーバーは CORS を意図的に無効にしているため、
> 管理 UI を作る場合はサーバー間で中継してください（[fhir-client](../../fhir-client) がその実装です）。
> 管理 API の 401 は `auth-failure-ban`（IP 単位の一時 BAN）には積みません。呼び出し元が単一 IP の
> 中継サーバーになるため、トークンの打ち間違いで FHIR API 全体が遮断されるのを避けています。
> ブルートフォース対策は専用のレート制限 `FHIR_RATE_ADMIN_IP`（既定 30/分）が担います。
> 起動文脈の発行（`/admin/launch_contexts`）はカルテの操作ごとに飛ぶので別枠 `FHIR_RATE_LAUNCH_IP`（既定 120/分）です。

## バリデーション（プロファイル検証）

検証は 3 層構成です。

1. **構造の検査**（`Fhir::Structure`）: 繰り返し要素が配列か、データ型がオブジェクトか、プリミティブの JSON 型
   （文字列・数値・真偽値）が合っているかを、全リソース型・`contained` の中まで FHIR R4 の基底定義と照合します。
   PostgreSQL に保存できない文字（U+0000 など）もここで拒否します。常に有効で、違反は 422 です
   （例: `"name": "abc"` → `Patient.name must be an array`）。違反があると以降の層は実行せず、`$validate` も
   構造の違反だけを報告します。必須項目・書式・未知の要素は見ません。要素の表は
   `vendor/fhir_r4/structure.json` に同梱しています。
2. **手書きバリデータ**（`app/services/*_validator.rb`）: 必須項目・値セット・日付書式・参照整合性など、
   リソースごとに要点をチェックします。常に有効で、違反は create/update/patch を 422 で拒否します。
   `Questionnaire` / `QuestionnaireResponse` については、下記のプロファイル検証エンジンが評価できない
   JASPEHR の FHIRPath invariant（`jsp-1`〜`jsp-10` / `jsr-1` / 医療機関番号の書式）もここで実装しています。
3. **プロファイル検証**（`app/lib/fhir/profile/`）: IG の StructureDefinition スナップショットを
   `vendor/<ig>/` に同梱し、それを解釈してカーディナリティ・未知要素・プリミティブ型書式・
   `fixed[x]`/`pattern[x]`・スライシング（`identifier`/`extension` の system/url 判別子、
   `contained` のプロファイル判別子）・vendor 内で解決できる required バインディング・
   参照先リソースの型（`targetProfile`）・FHIRPath invariant をチェックします。同梱している IG は 2 つです。

   | IG | 同梱先 | 対象リソース |
   |---|---|---|
   | [JP Core v1.2.0](https://jpfhir.jp/fhir/core/1.2.0/index.html) | `vendor/jp_core/` | プロファイルが `http://jpfhir.jp/fhir/core/...` の 25 リソース |
   | [JASPEHR v1.0.0](https://jaspehr.jp/wp-content/docs/full-ig_v1.0.0/site/index.html) | `vendor/jaspehr/` | `Questionnaire` / `QuestionnaireResponse` |

   検証の対象になるかは「そのプロファイル URL が vendor 済みか」だけで決まります
   （`Composition` / `Group` / `Task` / `Provenance` / `Appointment` / `Schedule` / `Slot` / `Flag` /
   `CarePlan` / `Goal` / `CareTeam` は JP Core に該当プロファイルが無く基底 HL7 プロファイルのため対象外で、
   手書きバリデータのみが働きます）。

   - **参照先の型**: `Patient/123` のようなリテラル参照が指す型を、要素の `targetProfile` が許す型と
     照合します。見るのは型だけで、参照先の実在は手書きバリデータの担当です。contained（`#id`）・
     `urn:uuid:`・識別子だけの論理参照、他 IG のプロファイルを指していて型を解決できない要素は検査しません。
   - **FHIRPath invariant**: 定義の `constraint.expression` を `Fhir::FhirPath`（FHIRPath のサブセット）で
     評価します。評価できない式は**報告せずにスキップ**します
     （`resolve()` を使う `ctm-1`、`htmlChecks()` を使う `txt-1` / `txt-2`、`contained` があるときの `dom-3`、
     タイムゾーンの有無が混在する日時比較、単位の異なる数量の比較など。型情報なしで JSON を評価するため、
     判断できないものは違反にしない方針です）。
     `severity` が `warning` の invariant は警告として `$validate` にだけ現れ、書き込みは止めません。
     全要素に付く `ele-1` と、ベストプラクティス扱いの invariant（`dom-6`: narrative 推奨）は同梱時に
     外しています。JASPEHR の `jsp-*` / `jsr-*` / 医療機関番号は手書きバリデータが担当するので、
     ここでは評価しません。
   - **プロファイル判別子のスライス**: `QuestionnaireResponse.contained` の `encounter` / `practitioner`
     スライスは、contained リソースの型で振り分けたうえで `JP_Encounter` / `JP_Practitioner` として
     検証します（JASPEHR の定義はスライスの説明文でしかプロファイルを示していないため、対応を
     `Fhir::Profile::ElementTree::SLICE_PROFILES` に持っています）。

   **非対象**: 外部ターミノロジー（ICD-10 / LOINC 等のコード実在チェック）、`type` 判別子のスライス。

### プロファイルの選択（派生プロファイル）

JP Core が 1 つのリソース型を複数のプロファイルに分けている場合、レジストリは既定のプロファイルに加えて
派生プロファイル（`profile_variants`）を持ちます。クライアントが書き込み時に `meta.profile` で派生
プロファイルを宣言すると、その宣言が保存され、既定の代わりに `meta.profile` として返り、検証もその
プロファイルに対して行われます。宣言しなければ従来どおり既定のプロファイルです。内容からプロファイルを
推測することはしません。

| リソース型 | 既定 | 宣言できる派生プロファイル |
|---|---|---|
| `Observation` | `JP_Observation_Common` | `LabResult` / `VitalSigns` / `BodyMeasurement` / `PhysicalExam` / `SocialHistory` / `Microbiology` / `Electrocardiogram` / `Endoscopy` / `Radiology_Findings` / `Radiology_Impression` / `DentalOral_*`（4 種） |
| `DiagnosticReport` | `JP_DiagnosticReport_Common` | `LabResult` / `Radiology` / `Endoscopy` / `Microbiology` / `DentalOral` |
| `ImagingStudy` | `JP_ImagingStudy_Radiology` | `JP_ImagingStudy_Endoscopy` |
| `Condition` | `JP_Condition` | `JP_Condition_Diagnosis` |
| `MedicationRequest` / `MedicationDispense` / `MedicationAdministration` / `MedicationStatement` | 内服・外用 | それぞれの `_Injection` |

```bash
curl -i -X POST http://localhost:3000/Observation -H 'Content-Type: application/fhir+json' \
  -d '{ "resourceType": "Observation",
        "meta": { "profile": ["http://jpfhir.jp/fhir/core/StructureDefinition/JP_Observation_LabResult"] }, ... }'
```

`meta.tag` と同じく、更新（PUT）で `meta.profile` を送らなければ宣言は外れて既定に戻ります。宣言できる
URL は `/metadata` の各リソースの `supportedProfile` に出ます。`$validate` は `?profile=` を指定しなければ、
ボディの宣言（無ければ既定）に対して検証します。

適用モードは `FHIR_PROFILE_VALIDATION` で切り替えます（既定 `warn`）。

| モード | `$validate` | create/update/patch |
|---|---|---|
| `off` | プロファイル検証なし（手書きバリデータのみ） | プロファイル違反はチェックしない |
| `warn`（既定） | プロファイル違反も issue として報告 | ブロックしない。違反は `Rails.logger.info` に記録 |
| `enforce` | プロファイル違反も issue として報告 | 手書きバリデータの違反と合わせて 422 で拒否 |

既存データ・既存クライアントが IG のスライシング/カーディナリティまで厳密に満たしているとは限らないため、
既定は `warn`（可視化のみ）です。`enforce` に切り替える前に、`$validate` や
`bundle exec rspec spec/lib/fhir/profile/payload_helpers_conformance_spec.rb` 相当のチェックで
実データの適合状況を確認してください。

`POST /{Resource}/$validate` はクエリパラメータ `?profile=<URL>` または Parameters リソースの
`profile` パラメータで、レジストリ既定以外のプロファイル URL を指定して検証できます。vendor されていない
URL を指定すると `code: "not-supported"` の issue が返ります（HTTP 200、手書きバリデータの結果は含まれます）。

**同梱データの再生成**: IG のバージョンが上がった場合や `Fhir::ResourceRegistry` にプロファイル URL を
追加/変更した場合は、該当する rake タスクで `vendor/` 以下を再生成してコミットしてください。
ランタイムはコミット済みの同梱データのみを読み、ネットワークアクセスは一切行いません。

```bash
# JP Core: jpfhir.jp は .../core/<version>/package.tgz という URL 規則なのでバージョン指定だけで済む
JP_CORE_PACKAGE_VERSION=1.3.0 bundle exec rake jp_core:vendor

# JASPEHR: 配布パスに URL 規則が無いため URL 側が主。バージョンは _meta のラベルにのみ使われる
JASPEHR_PACKAGE_URL=https://jaspehr.jp/wp-content/docs/full-ig_v1.1.0/site/package.tgz \
  JASPEHR_PACKAGE_VERSION=1.1.0 bundle exec rake jaspehr:vendor
```

どちらも `*_PACKAGE_URL` を指定すればプレリリース版やローカルミラーを読み込めます（指定時はこちらが優先）。
vendor する範囲は各 IG の性質に合わせています。JP Core は自身の canonical 名前空間
（`http://jpfhir.jp/fhir/core/`）に一致するものだけを辿り、JASPEHR は依存する SDC 拡張・JP-CLINS eCS 拡張・
自前の ValueSet/CodeSystem をすべてパッケージに同梱しているため「パッケージが定義している canonical か」で
判定します。

**JASPEHR 対応の既知の制限**:

- `item.type` / `itemControl` / expression language の各 ValueSet は HL7 基底 CodeSystem を include して
  一部を exclude する構成で、その基底 CodeSystem は同梱していません。展開できない値セットは
  「不明」として検査をスキップするため、代わりに手書きバリデータ（`Fhir::Terminology`）が同じ制約を検査します。
- `QuestionnaireResponse.contained` のスライスは判別子が `profile` 型で、本エンジンは `value` 型のみ
  対応するため検査されません（安全側にスキップ）。
- SDC の `$populate` / `$extract` オペレーションは未実装です。

## エラーレスポンス例

```json
{
  "resourceType": "OperationOutcome",
  "issue": [
    {
      "severity": "error",
      "code": "required",
      "diagnostics": "Patient.identifier is required (JP Core: 1..*)",
      "expression": ["Patient.identifier"]
    }
  ]
}
```
