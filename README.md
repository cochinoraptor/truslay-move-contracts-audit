# Truslay Move Contracts - HackenProof Audit Scope

On-chain agent identity and spending controls for Truslay, packaged for the HackenProof audit of
Contract No. 23112026/01 (hProof OÜ).

## Audit scope

| Path | Lines | Role |
|---|---|---|
| `sources/agent_identity.move` | 105 | `Agent` object: registration, ownership, activation flag, revocation |
| `sources/spending_policy.move` | 211 | `SpendingPolicy` object: per-transaction limit, daily budget, recipient allowlist, transfer evaluation |

Only these two modules are in scope. Everything else in this repository exists to support the
review: the package manifest, the test modules, and the documentation.

**Frozen commit:** `2309cafb6bea3fcad04b123d72f774f95e216ad5`

The two modules are byte-identical to that commit. Their SHA-256 digests are:

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `715bddd7e7a6a5c134274d3f7edf889027536a817261d85973d077947d8b4f6c` |
| `sources/spending_policy.move` | `baa92994e12aacd017de78e8cdfa95052e6090b7f1679efc613a1943c9375d30` |

Reproduce with:

```bash
sha256sum sources/*.move
git rev-parse HEAD
```

## Build and test

Requirements: the Sui CLI, version 1.84 or newer. The package uses Move 2024
(`edition = "2024.beta"`). Verified here with `sui 1.84.2-fdbc1e0e2ed8` on Windows x86-64.

```bash
sui --version
sui move build
sui move test
```

Expected result: the build succeeds (with linter warnings only), and all 23 unit tests pass.
The verbatim output of the reference run is in [`docs/TEST_REPORT.md`](docs/TEST_REPORT.md).

`Move.lock` is committed. It pins the Sui framework to commit
`e83d69069e4023cce4a2dcde2b9c74384418fee1`, so `sui move build` resolves the same dependency
tree on any machine even though `Move.toml` names the `framework/mainnet` branch.

## Repository layout

```
.
├── Move.toml                 # package manifest: name, edition, Sui framework dependency, addresses
├── Move.lock                 # resolved dependency pins (framework commit)
├── sources/
│   ├── agent_identity.move   # in scope
│   └── spending_policy.move  # in scope
├── tests/
│   ├── agent_identity_tests.move    # 6 tests
│   ├── spending_policy_tests.move   # 12 tests
│   └── boundary_tests.move          # 5 tests (fail-closed and window boundary cases)
├── docs/
│   ├── TEST_REPORT.md        # verbatim build and test output
│   ├── DELIVERY_INDEX.md     # Clause 2.3 requirement -> file map
│   ├── COVERAGE_MATRIX.md    # edge case -> test or documented N/A
│   └── LAYER7_ANCHORING.md   # how these modules feed the Layer 7 ledger-root anchor
├── SPECIFICATION.md          # full technical specification, function by function
├── BUSINESS_LOGIC.md         # plain-language behaviour and platform context
├── DELIVERY_CHECKLIST.md     # delivery and verification checklist
└── AUDIT_FINDINGS_INTERNAL.md # client's own findings register (not part of the submission)
```

## Documentation map

- Start with [`docs/DELIVERY_INDEX.md`](docs/DELIVERY_INDEX.md): it maps each Clause 2.3
  deliverable to the file that satisfies it.
- Technical behaviour, function by function, with abort codes and invariants:
  [`SPECIFICATION.md`](SPECIFICATION.md).
- Business intent for non-technical readers: [`BUSINESS_LOGIC.md`](BUSINESS_LOGIC.md).
- Edge-case coverage and the reasons for each documented gap:
  [`docs/COVERAGE_MATRIX.md`](docs/COVERAGE_MATRIX.md).

## Out of scope

The Truslay SDK, the off-chain firewall service, the console, the deployment pipeline and the
deployed bytecode are not part of this review. The package address is `0x0`: nothing has been
published, so no on-chain object exists yet. The Layer 7 ledger-root anchoring is written by the
payment path, not by these modules - see [`docs/LAYER7_ANCHORING.md`](docs/LAYER7_ANCHORING.md).

## License

MIT. See [`LICENSE`](LICENSE).

## Contact

Luis Guillermo Sanchez Jaramillo - Truslay - sanchezluis7984@gmail.com
