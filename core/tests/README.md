# core/tests

- `conformance/`: JSON cases, each a store config plus a list of
  request → expected response steps. The Zig core runs them, and so does
  every wrapper, so all languages are held to the same behaviour.
- `fixtures/vaults/`: small example vaults used to build the cases and by
  disk backend tests.

The case format is documented in the book under Reference → Conformance Suite.
