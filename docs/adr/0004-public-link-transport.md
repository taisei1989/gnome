# Network policy for automatic link previews

Accepted. The macOS app uses default App Transport Security with no Info.plist exceptions.

## Public previews

Board URLs remain available to open in the system browser. Automatic titles, GitHub and Google public-page fallbacks, and provider icons use `GnomeIntegrations.PreviewClient`. Previews require HTTPS on port 443. URLs containing credentials, single-label or local hostnames, scoped addresses, and non-public IPs are ineligible. The icon service receives only a fixed provider domain.

For each hop, the system resolver looks up the absolute hostname. Every address in its answer must pass the public unicast checks. The system libcurl adapter connects using only that approved list and verifies TLS against the original hostname. A fresh handle has no cookies, client credentials or shared cache. A system proxy or PAC route skips enrichment when it would prevent direct peer verification. The app does not send the board URL to a proxy to determine its destination. See the [libcurl connection routing documentation](https://curl.se/libcurl/c/CURLOPT_CONNECT_TO.html) and the [IPv4](https://www.iana.org/assignments/iana-ipv4-special-registry/) and [IPv6](https://www.iana.org/assignments/iana-ipv6-special-registry/) special-purpose registries.

The client follows up to three HTTP redirects and validates each destination, including same-host redirects. Redirect bodies share the byte budget with the final response. A title has eight seconds and 300,000 decoded bytes. An icon has six seconds and must be a PNG of at most 75,000 bytes. An unavailable preview leaves the saved URL intact.

## Authenticated connections

T3 runtime configuration selects the loopback address and port. The bridge accepts `127.0.0.1`, `[::1]`, and `localhost` (connected as IPv4 loopback). A remote runtime is refused before the CLI issues a token. Requests go directly to `/mcp` and never follow redirects. The bridge revokes an issued token after either success or failure. Plain HTTP is supported on loopback. The built macOS app completed catalog reads on both address families with default ATS.

Google Drive, Slack and Notion keep their authenticated clients. Their service requests refuse redirects. The Google Drive thumbnail is one of them: the link comes from the Drive API's reply and the Bearer goes only to an HTTPS `googleusercontent.com` host, the 3xx itself is the answer, the image is at most 4,000,000 bytes, and the exchange has the request timeout as its time budget. OAuth discovery and token requests require HTTPS. Browser authorization callbacks to a temporary local listener remain supported.

## Verification

`PreviewClientTests` exercises mixed DNS answers, address changes, forbidden destinations, and redirect budgets. `PinnedHTTPSTests` exercises system libcurl against a local TLS fixture with a temporary CA. `make conformance` checks the bridge against IPv4 and IPv6 MCP servers, including a refused credentialed redirect and session revocation. The bundle test checks the shipping Info.plist. The embedded MCP helper has no dependency on `GnomeIntegrations` and performs no automatic preview fetches.
