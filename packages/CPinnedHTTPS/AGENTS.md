# CPinnedHTTPS

The single-hop macOS system libcurl adapter used by GnomeIntegrations (ADR 0004).
Swift validates the URL and every numeric peer before calling this adapter.
Keep routing, TLS hostname verification, byte limits and timeouts together.
A new easy handle per hop must never automatically redirect, consult a proxy or persist credentials.

The package test uses a loopback TLS server and a disposable CA supplied only to its test handle.
