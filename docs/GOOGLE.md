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

**Settings > 連携 > Google > Google でログイン.** One click: the system sheet opens Google's consent screen, you approve, and
the row shows 接続済み (your email). Links that failed before are retried immediately, and Google links already stored as
titled are looked up once more: an earlier public-page fallback may have stored a sign-in or error page's title.

A Gnome release carries a Google OAuth client of its own when the project owner configured one (see
[For the owner](#for-the-owner-building-gnome-with-its-google-client)), so there is nothing to create or paste. Google
documents that the client secret of an installed app "is obviously not treated as a secret"
([OAuth 2.0 for installed apps](https://developers.google.com/identity/protocols/oauth2)), so the id and secret sit in the app
bundle. Tokens, and the account email, live in the macOS Keychain only. A build without a built-in client (a fork, a dev
build) shows client ID and secret fields instead: see [Using your own client](#using-your-own-client).

If the row says 再接続が必要です (Google rejected the refresh token), press Google でログイン again.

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
previews. Press 切断, then sign in again to grant the new scope.

## Previews

- Only the issue open in the inspector loads previews, and each of its Google links is tried once per session, only while
  Google is connected. A failed attempt is not retried until the cache is cleared.
- The cache is cleared when the Google connection changes (so another account never sees the last account's files) and by
  Settings > 連携 > リンク情報を再取得.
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
- A title and a preview share one token refresh: a 401 refreshes once per connection (single flight) and asks again, and an
  answer obtained with a replaced or disconnected account's token is dropped.
- The sign-in sheet ends when Google redirects back (the loopback `http://127.0.0.1:<port>/` only answers a request with
  `state` and `code` or `error`; anything else gets a 404) or when you close it, which cancels the connect. The flow uses PKCE.
- 切断 first deletes the Keychain item (including the client ID and secret), then revokes that token at Google (best
  effort). If the Keychain refuses the delete nothing is revoked, and the row stays as it was instead of showing 未接続.
  切断 does nothing while a sign-in is still in progress.

## For the owner: building Gnome with its Google client

A published Gnome needs one OAuth client, which every user's sign-in goes through. Create it once, in a Google Cloud project of
your own:

1. Open the [Google Cloud console](https://console.cloud.google.com/) and create a **dedicated project for Gnome**. Do not
   reuse a project that holds other OAuth clients: 切断 revokes the token at Google, and Google's revocation can revoke the
   grants given to that project, including those of other OAuth clients in it
   ([Google's revocation docs](https://developers.google.com/identity/protocols/oauth2/native-app#tokenrevoke)).
2. **APIs & Services > Library**: enable the **Google Drive API**.
3. **Google Auth Platform** (OAuth consent screen): choose **External** (or **Internal** for a Workspace-only audience). Under
   **Data Access** add the scope `https://www.googleapis.com/auth/drive.readonly`. Under **Audience**, while the app is in
   Testing, add every account that should sign in as a **test user**.
4. **Clients > Create client**, application type **Desktop app**. Copy the **Client ID** and **Client secret**.
5. Give the build the client:
   - locally (`make app`, `make run-dev`): create `apps/macos/Config/GoogleClient.xcconfig` (gitignored, never commit it):

     ```
     GNOME_GOOGLE_CLIENT_ID = 1234-abc.apps.googleusercontent.com
     GNOME_GOOGLE_CLIENT_SECRET = GOCSPX-...
     ```

   - for releases: add the repository secrets `GNOME_GOOGLE_CLIENT_ID` and `GNOME_GOOGLE_CLIENT_SECRET`. The release
     workflow writes that xcconfig from them before `make app`, when both are set (it never echoes them). Without them the
     release has no built-in client and shows the paste-your-own fields.

   `Config/App.xcconfig` carries the two values into `Info.plist` as `GnomeGoogleClientID` / `GnomeGoogleClientSecret`.

What this means for users, given that `drive.readonly` is a restricted scope:

- **Testing status**: only the test users you list (at most 100) can sign in, and Google expires refresh tokens after **7
  days**, so Gnome shows 再接続が必要です about weekly; the user presses Google でログイン again.
- **In production without Google's verification**: any account can sign in, behind an "unverified app" warning, and the
  project is capped at **100 users** over its lifetime.
- **Verified**: lifting the cap and the warning requires Google's OAuth app verification, which for a restricted scope includes
  an annual security assessment. Plan for that before sharing Gnome widely, or use **Internal** inside a Workspace.

## Using your own client

A build without a built-in client (and anyone who prefers their own Google Cloud project) pastes a client instead. Follow
steps 1 to 4 above for a project of your own (the audience can be just you, as the only test user), then in Gnome
**Settings > 連携 > Google**: paste the client ID and secret, click **接続**, and approve the consent screen. The row has a
button that opens the page where the client is created.

- 再接続が必要です keeps the row's 接続 (it reuses the stored client) and also shows the client ID and secret fields, so a
  new client can be pasted there, and 切断.
- A credential stored by an earlier version keeps refreshing with its own client: the stored client ID and secret are what
  every refresh sends, whichever client the app has built in.
- To move from your own client to the app's built-in one, press 切断 first (a connected row offers only that), then Google でログイン.
