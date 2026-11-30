# Connecting Google (link titles for Docs, Sheets, Slides and Drive)

Links to Google Docs, Sheets, Slides, Forms, Drawings and Drive files or folders show the file name as their title once
Gnome is connected to your Google account. Without it, a private file shows "取得失敗" (`google_not_connected`), because
Google answers an unauthenticated request with a login error page that has no title. Files shared with "anyone with the
link" still work without connecting.

Google has no dynamic client registration, so Gnome cannot ship a client ID. You create your own OAuth client once (about
five minutes) and paste its ID and secret into Gnome. The client ID, secret and tokens are stored in the macOS Keychain only.

The only scope the app requests is `drive.metadata.readonly`. Google grants it as read access to file metadata (names,
owners and so on; Google classes it as a restricted scope), and it does not allow reading file contents or changing
anything. Gnome itself makes only two calls with it: `files.get?fields=name` (the title) and
`about?fields=user(emailAddress)` (the email shown in Settings > 連携 > Google). Once connected, the Drive file ids found in
your board links are sent to the Google Drive API with your token.

## Setup

1. Open the [Google Cloud console](https://console.cloud.google.com/) and create a **dedicated project for Gnome**. Do
   not reuse a project that holds other OAuth clients: 切断 revokes the token at Google, and Google's revocation can
   revoke the grants you gave to that project, including those of other OAuth clients in it
   ([Google's revocation docs](https://developers.google.com/identity/protocols/oauth2/native-app#tokenrevoke)).
2. **APIs & Services > Library**: enable the **Google Drive API**.
3. **Google Auth Platform** (OAuth consent screen):
   - Workspace account: choose **Internal**.
   - Otherwise choose **External**, then under **Audience** add your own Google account as a **test user**. In Testing
     mode, refresh tokens expire after 7 days, so Gnome will show 再接続が必要です weekly. Press 再接続 (the stored client
     is reused). For personal use, keep the app in Testing (or Internal). Publishing an app that uses a restricted scope
     to other users requires Google's verification; switching to Production without it shows an "unverified app" warning
     and is not meant for sharing.
4. **Clients > Create client**, application type **Desktop app**. Copy the **Client ID** and **Client secret**
   (Settings > 連携 > Google has a button that opens the page).
5. In Gnome, **Settings > 連携 > Google**: paste the client ID and secret, then click **接続**. Approve the consent screen in
   the sheet that opens.

The row then shows 接続済み (your email). Links that failed before are retried immediately, and Google links already
stored as titled are looked up once more: an earlier public-page fallback may have stored a sign-in or error page's title.

## Behaviour

- The title is the Drive file name, without the ` - Google ドキュメント` suffix the web page adds (divergence D15).
- A link to a file you cannot open shows `google_not_found` ("Googleで見つかりません。アクセス権があるか確認してください。").
- Older link-shared files need a resource key. The `resourcekey` query parameter of the link is sent to Drive as
  `X-Goog-Drive-Resource-Keys: <id>/<key>`.
- Recognised links: `docs.google.com` (document, spreadsheets, presentation, drawings, file, forms), `drive.google.com`
  (`file/d/<id>`, `drive/folders/<id>`, exactly `/open?id=` or `/uc?id=`) and `drive.usercontent.google.com`
  (exactly `/download?id=` or `/uc?id=`).
- The public-page fallback (no connection, or a 403/404 from Drive) accepts a title only from a 2xx page that is not on
  `accounts.google.com`. A private file's redirect to the sign-in page, and a titled "not found" page, are failures
  (`google_not_connected` / `google_not_found`), never stored as the file name.
- A rate-limit or quota 403 from Drive, and a 429 from the token endpoint, are `fetch_failed`: temporary, no fallback
  and no 再接続が必要です.
- 再接続が必要です keeps the row's 接続 (reuses the stored client) and also shows the client ID and secret fields, so a
  new client can be pasted there, and 切断. If the Keychain refuses to delete the credential, 切断 leaves the row as it
  was instead of showing 未接続.
- The sign-in sheet ends when Google redirects back (the loopback only answers a request with `state` and `code` or
  `error`; anything else gets a 404) or when you close it, which cancels the connect.
- 切断 first deletes the Keychain item (including the client ID and secret), then revokes that token at Google (best
  effort). If the Keychain refuses the delete nothing is revoked. 切断 does nothing while a 接続 is still in progress.
- Once connected, the Drive API is asked first, even for a public file; the public page is only the fallback.
- A download link (`drive.usercontent.google.com/download|uc`, `drive.google.com/uc|open`) is never fetched as a page by the
  fallback: Gnome fetches the file's view page (`drive.google.com/file/d/<id>/view`, with the resource key when present).
- The sign-in uses a loopback redirect (`http://127.0.0.1:<port>/`), which Google allows for Desktop clients, and PKCE.
