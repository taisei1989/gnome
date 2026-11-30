# Connecting Google (link titles and previews for Docs, Sheets, Slides and Drive)

Once Gnome is connected to your Google account, links to Google Docs, Sheets, Slides, Forms, Drawings and Drive files or
folders show

- the **file name** as their title, and
- a **preview image** (the file's thumbnail) under the link row in the inspector, for the issue you have open. Clicking the
  preview opens the link. A folder, a form or a file Drive has no thumbnail for shows the title only.

Without a connection, a private file shows "取得失敗" (`google_not_connected`), because Google answers an unauthenticated
request with a login error page that has no title, and it has no preview. Files shared with "anyone with the link" still get
their title without connecting.

## Signing in

Gnome talks to Google through an OAuth client that **you** own, in a Google Cloud project of your own. A published Gnome
release carries no client, so nobody else's sign-in goes through your project and yours goes through no one else's. Tokens,
the client and the account email live in the macOS Keychain only.

**A release build (`make install-app`, the in-app updater).** Settings > 連携 > Google shows client ID and secret fields. Paste
your client once (see [Creating your client](#creating-your-client)), click **接続** and approve the consent screen. The row
then shows 接続済み (your email). The client stays in the Keychain with the tokens, so an app update keeps the connection, and
再接続が必要です is one click on the row's 接続 (it reuses the stored client).

**A local build (`make app`, `make run-dev`) with `apps/macos/Config/GoogleClient.xcconfig`.** The build carries your client,
and the row is one button, **Google でログイン**. The file is gitignored and only ever on your Mac.

Links that failed before are retried as soon as you connect, and Google links already stored as titled are looked up once
more: an earlier public-page fallback may have stored a sign-in or error page's title.

## What the app is allowed to do

The only scope the app requests is `https://www.googleapis.com/auth/drive.readonly`: read-only access to the files and
metadata of the files you can open. Google classes it as a restricted scope. It does not allow changing or deleting anything.

The app itself makes three kinds of request with it, and no others:

- `files.get?fields=name` for the title (and `supportsAllDrives=true`);
- `files.get?fields=thumbnailLink`, then a GET of that link for the preview image. The link is short-lived (Google says "on the
  order of hours"), so it is asked for again each session and never stored;
- `about?fields=user(emailAddress)` for the email shown in the Settings row.

It never downloads or exports a file's content. Why not the narrower `drive.metadata.readonly`: Drive fills in
`thumbnailLink` only when the requesting app can access the file's content, so a metadata-only token gets titles but no
preview.

Where your data goes: the Drive file ids found in your board links go to the Google Drive API with your token. A preview
image is fetched with your token from Google's image host, and only from an `https` URL on `googleusercontent.com` or one of
its subdomains (any other host gets no request and no token, and a redirect is not followed). Preview images are kept in
memory for the session (at most 50), never in `board.json` or on disk.

**Connected before previews existed?** The earlier token only had `drive.metadata.readonly`, so it gets titles but no
previews. Gnome records the scopes Google grants (the `scope` of every token answer), and a connection that has not recorded
`drive.readonly` shows 再接続が必要です, while its titles keep working. Press 接続: the stored client is reused, so there is
nothing to paste, and Google asks for the new scope once. (A local build's Google でログイン signs in with the build's own
client instead, which replaces the stored one.) The row also shows 切断,
in both builds. The same happens when you untick the Drive permission on Google's consent screen.

## Previews

- Only the issue open in the inspector loads previews, and each of its Google links is tried once per session, only while
  Google is connected with `drive.readonly`. A failed attempt is not retried until the cache is cleared. Closing the issue,
  or opening another, stops its load before the next link; the links left are tried when that issue is opened again.
- The cache is cleared when the Google connection changes (so another account never sees the last account's files) and by
  Settings > 連携 > リンク情報を再取得. 切断 clears it at once, not when Google's revocation answers.
- The image is fitted inside the row's width and 160 pt, never enlarged beyond its own size, and read as an image of at
  most 4 MB (`image/*`, not SVG).
- A preview needs a credential: there is no public fallback, because Drive gives no thumbnail to an anonymous caller.

## Behaviour of titles

- The title is the Drive file name, without the ` - Google ドキュメント` suffix the web page adds (divergence D15).
- A link to a file you cannot open shows `google_not_found` ("Googleで見つかりません。アクセス権があるか確認してください。").
- Older link-shared files need a resource key. The `resourcekey` query parameter of the link is sent to Drive as
  `X-Goog-Drive-Resource-Keys: <id>/<key>`, for the title and for the thumbnail.
- Recognised links: `docs.google.com` (document, spreadsheets, presentation, drawings, file, forms), `drive.google.com`
  (`file/d/<id>`, `drive/folders/<id>`, exactly `/open?id=` or `/uc?id=`) and `drive.usercontent.google.com`
  (exactly `/download?id=` or `/uc?id=`).
- The public-page fallback (no connection, or a 403/404 from Drive) accepts a title only from a 2xx page that is not on
  `accounts.google.com`. A private file's redirect to the sign-in page, and a titled "not found" page, are failures
  (`google_not_connected` / `google_not_found`), never stored as the file name.
- A rate-limit or quota 403 from Drive, and a 429 from the token endpoint, are `fetch_failed`: temporary, no fallback
  and no 再接続が必要です.
- Once connected, the Drive API is asked first, even for a public file; the public page is only the fallback.
- A download link (`drive.usercontent.google.com/download|uc`, `drive.google.com/uc|open`) is never fetched as a page by the
  fallback: Gnome fetches the file's view page (`drive.google.com/file/d/<id>/view`, with the resource key when present).
- A title and a preview's Drive API request share one token refresh: a 401 refreshes once per connection (single flight) and
  asks again, and an answer obtained with a replaced or disconnected account's token is dropped. The preview image itself is
  a single request with the current token, and only while the account that answered the Drive API request is still
  connected: it never refreshes, retries or marks the credential, and any answer but a 2xx image is just no preview.
- Nothing Google answers is cached: Gnome's Google session has no URL cache and no cookie store.
- The sign-in sheet ends when Google redirects back (the loopback `http://127.0.0.1:<port>/` only answers a request with
  `state` and `code` or `error`; anything else gets a 404) or when you close it, which cancels the connect. The flow uses PKCE.
- 切断 first deletes the Keychain item (including the client ID and secret), then revokes that token at Google (best
  effort). If the Keychain refuses the delete nothing is revoked, and the row stays as it was instead of showing 未接続.
  切断 does nothing while a sign-in is still in progress.

## Creating your client

Do this once. Keep the project to yourself: in Testing status only the accounts you list can sign in through it.

1. Open the [Google Cloud console](https://console.cloud.google.com/) and create a **dedicated project for Gnome**. Do not
   reuse a project that holds other OAuth clients: 切断 revokes the token at Google, and Google's revocation can revoke the
   grants given to that project, including those of other OAuth clients in it
   ([Google's revocation docs](https://developers.google.com/identity/protocols/oauth2/native-app#tokenrevoke)).
2. **APIs & Services > Library**: enable the **Google Drive API**. It is free; the project needs no billing account.
3. **Google Auth Platform** (OAuth consent screen): choose **Internal** if your account is in a Google Workspace, otherwise
   **External**. Under **Data Access** add the scope `https://www.googleapis.com/auth/drive.readonly`. Under **Audience** add
   your own account as the only **test user**, and leave the app in **Testing**: never publish it to production.
4. **Clients > Create client**, application type **Desktop app**. Copy the **Client ID** and **Client secret** (Settings >
   連携 > Google has a button that opens this page).
5. Paste them into Settings > 連携 > Google, or, for local builds, create `apps/macos/Config/GoogleClient.xcconfig` (gitignored,
   never commit it):

   ```
   GNOME_GOOGLE_CLIENT_ID = 1234-abc.apps.googleusercontent.com
   GNOME_GOOGLE_CLIENT_SECRET = GOCSPX-...
   ```

   `Config/App.xcconfig` carries the two values into `Info.plist` as `GnomeGoogleClientID` / `GnomeGoogleClientSecret`. The
   release workflow never writes this file, so a published release has no client.

What Testing status means: an External app in Testing gets refresh tokens that Google expires after **7 days**, so Gnome shows
再接続が必要です about weekly; one click on 接続 (or Google でログイン in a local build) renews it. An Internal app has no such
expiry. Anyone who is not a test user is refused by Google ("access blocked") even if they hold the client ID.

Notes on the stored client:

- 再接続が必要です keeps the row's 接続 (it reuses the stored client) and also shows the client ID and secret fields, so a
  new client can be pasted there, and 切断. With a built-in client the row has no fields, only Google でログイン and 切断.
- A credential stored by an earlier version keeps refreshing with its own client: the stored client ID and secret are what
  every refresh sends, whichever client the build carries.
- To switch to another client, press 切断 first (a connected row offers only that), then connect with the new one.
