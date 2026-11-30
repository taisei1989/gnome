# Connecting Google (link titles for Docs, Sheets, Slides and Drive)

Links to Google Docs, Sheets, Slides, Forms, Drawings and Drive files or folders show the file name as their title once
Gnome is connected to your Google account. Without it, a private file shows "取得失敗" (`google_not_connected`), because
Google answers an unauthenticated request with a login error page that has no title. Files shared with "anyone with the
link" still work without connecting.

Google has no dynamic client registration, so Gnome cannot ship a client ID. You create your own OAuth client once (about
five minutes) and paste its ID and secret into Gnome. The only scope requested is `drive.metadata.readonly`: Gnome reads
file names and nothing else, and cannot read file contents or change anything. The client ID, secret and tokens are stored
in the macOS Keychain only.

## Setup

1. Open the [Google Cloud console](https://console.cloud.google.com/) and create a project (or pick one).
2. **APIs & Services > Library**: enable the **Google Drive API**.
3. **Google Auth Platform** (OAuth consent screen):
   - Workspace account: choose **Internal**.
   - Otherwise choose **External**, then under **Audience** add your own Google account as a **test user**. In Testing
     mode, refresh tokens expire after 7 days, so Gnome will show 再接続が必要です weekly. Press 再接続 (the stored client
     is reused). Publishing the app to Production removes the limit but shows an "unverified app" warning on consent.
4. **Clients > Create client**, application type **Desktop app**. Copy the **Client ID** and **Client secret**
   (Settings > 連携 > Google has a button that opens the page).
5. In Gnome, **Settings > 連携 > Google**: paste the client ID and secret, then click **接続**. Approve the consent screen in
   the sheet that opens.

The row then shows 接続済み (your email). Links that failed before are retried immediately.

## Behaviour

- The title is the Drive file name, without the ` - Google ドキュメント` suffix the web page adds (divergence D15).
- A link to a file you cannot open shows `google_not_found` ("Googleで見つかりません。アクセス権があるか確認してください。").
- 切断 revokes the token at Google (best effort) and deletes the Keychain item, including the client ID and secret.
- The sign-in uses a loopback redirect (`http://127.0.0.1:<port>/`), which Google allows for Desktop clients, and PKCE.
