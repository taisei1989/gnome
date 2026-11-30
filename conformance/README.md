# Protocol compatibility

The goldens record taskboard v0.2.0 responses and disk changes on synthetic boards. The public distribution includes these recordings, the wire version and the expected design palette. The original application and the live differential harness are omitted.

Run `make check` for in-process replay, unit tests and fixture digest checks. Run `make conformance` to replay the protocol through the release executable. The golden manifest and `CONTRACT.sha256` protect the expected outputs from accidental changes.
