# Proposed: network policy for automatic link previews

Status: proposed for review. The implementation PR will change the app's network behavior.

## What connects today

`LinkEnricher` passes a board link to `WebTitles.title`. It accepts HTTP and HTTPS, disables request cookies, and calls `HTTPFetch.get`. The fetch has an eight-second deadline and a 300,000-byte body limit. Neither component selects the peer address or authorizes redirect destinations. The app's Info.plist sets `NSAllowsArbitraryLoads`. The embedded MCP executable also needs an application-level destination policy wherever it uses the same integration.

The favicon path sends a fixed service name to Google for recognized providers. T3 reads the server origin from local runtime configuration and posts an authenticated request to its MCP endpoint. Slack, Notion and GitHub have their own authenticated integrations. Each of these has a different set of intended recipients.

## Proposed behavior

| Operation | Permitted destination and behavior |
| --- | --- |
| Automatically fetch a title from a board URL | HTTPS on the standard port, with a public destination at every connection and redirect. Reject embedded credentials, single-label names, local names and scoped addresses. Use an isolated session without cookies, credentials or shared cache. A denied or unavailable preview leaves the saved link usable. |
| Fetch a provider icon | Retain the fixed service-name list. Apply the public transport policy to the request and any redirect. Other board hosts must never reach the icon service. |
| Contact the local T3 bridge | Authorize the configured loopback origin and port before issuing the token or sending the request. Permit local HTTP only for that origin. Disable redirects on authenticated calls. Inventory remote T3 configurations before committing to loopback-only support. |
| Slack, Notion and GitHub | Keep provider credentials in their dedicated integrations. Verify authenticated redirects and OAuth-discovered endpoints separately before removing the global ATS exception. |
| Open a link at the user's request | Leave navigation to the system browser. Automatic previews have a narrower destination policy. |

## Connection and redirect decisions

Normalize and validate the URL once per hop. Reject non-global, shared, multicast, reserved and special-use destinations for both address families, including loopback, private and link-local addresses. Normalize IPv4-mapped IPv6 and handle translated addresses conservatively. Reject mixed public/private DNS answers. Reference the [IPv4](https://www.iana.org/assignments/iana-ipv4-special-registry/) and [IPv6](https://www.iana.org/assignments/iana-ipv6-special-registry/) registries when implementing the classifier.

The transport must connect to an address it validated, while verifying TLS against the original hostname. A hostname lookup followed by an independent URLSession lookup leaves a gap between validation and connection. Select a transport that binds the validated endpoint to the connection and preserves platform certificate validation. Skip the preview when the transport or a proxy cannot establish that guarantee.

Disable automatic redirects. Resolve each Location against the current URL and repeat the destination checks before sending the next request. Propose a maximum of three redirects, with one time and byte budget for the entire operation. Log only the reason category. Board URLs, query strings and resolved addresses can contain private data.

## Implementation and acceptance

1. Add integration tests using an injected resolver and recording transport. Cover public IPv4/IPv6, private and mixed answers, mapped addresses, DNS changes between lookups, relative redirects, redirects to private addresses, HTTPS downgrades and redirect loops. For a rejected destination assert zero outgoing requests to it. Preserve title parsing and existing timeout/size behavior on the success path.
2. Route title and favicon requests through the validated transport in both entry points. Record intentional changes to reference behavior in the divergence registry and review fixture implications. Keep the board URL available when enrichment fails.
3. Exercise T3 over IPv4 and IPv6 loopback in the bundled app on macOS 26 with a test runtime and dummy credentials. Check that an unexpected origin or redirect receives no token. Remove `NSAllowsArbitraryLoads` and test the shipped Info.plist. Evaluate a narrow loopback exception only if this test demonstrates a need. Apple's local-networking exception also affects other local destinations. [Apple ATS documentation](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking)
4. Before merging the implementation, confirm the intended behavior for HTTP-only previews, remote T3 servers and system proxy configurations. Use isolated integration tests and a bundled-app smoke test with approved test endpoints.
