# Truslay Agent Firewall — HackenProof Audit Scope

On-chain agent identity and spending controls for Truslay, packaged for the HackenProof audit of
Contract No. 23112026/01 (hProof OÜ).

## Audit scope

| Path | Lines | Role |
|---|---|---|
| `sources/agent_identity.move` | 345 | `AgentRegistry`, `AgentIdentity` (shared): registration, metadata, reputation, one-way revocation, `AdminCap` |
| `sources/spending_policy.move` | 667 | `SpendingPolicy<T>` (shared) and `ApprovalProof`: per-tx / 24 h limits, allowlist, pause/revoke, atomic check, proof lifecycle |
| `sources/mock_usdc.move` | 37 | **Test fixture only** (`MOCK_USDC` one-time witness + `mint`). Out of audit scope. |

Only the two modules above are in scope. Everything else — the manifest, the tests and the
documentation — exists to support the review.

**Code state:** the `agent_firewall` package in this working tree. git `HEAD` is
`295839d4dac7f174ee61081d1aef03e37b6355a9`; the `agent_firewall` rewrite is the uncommitted delta on
top of it. SHA-256 digests:

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `dab816fb8425c37f96de777df2bc94a217138722cb20e4d72e9674e27482f964` |
| `sources/spending_policy.move` | `40af34e236bb507a0713029120913a204b72b38cbe2888f83abc283e516b8d60` |
| `sources/mock_usdc.move` | `12e3ced8c95f5e1c63a7fdb1d5a228de5e5c762f7052bee92e4776e43481e6c2` |

## What the contracts do

They move **authorization**, never USDC. Two settlement paths:

- **Atomic gate** — `check_and_update` / `check_and_update_with_identity` is called in the same PTB as
  the `Coin<USDC>` split and transfer; an abort reverts the payment.
- **Approval proof** — `generate_approval_proof` mints an `ApprovalProof` capability (budget debited at
  issuance) that an off-chain settlement service can require and `consume_approval_proof` burns.

The identity kill switch (`revoked`) is enforced on the identity-aware paths through
`agent_identity::assert_active`. Both objects are **shared**, which is what lets the agent act
autonomously and lets Truslay sponsor gas.

## Build and test

Requirements: the Sui CLI, version 1.85 or newer. The package uses Move 2024
(`edition = "2024.beta"`). Verified here with `sui 1.85.2-e36218779b8c` on Windows x86-64.

```bash
sui --version
sui move build
sui move test
```

Expected result: build exit 0 (19 linter warnings, no errors) and **35 unit tests passing, 0 failed**.
The verbatim output of the reference run is in [`docs/TEST_REPORT.md`](docs/TEST_REPORT.md).

`Move.lock` is committed. It pins the Sui framework and MoveStdlib to commit
`25e8dad32548bef9386a084f45e5ef233817d81b` (environment `testnet`), so `sui move build` resolves the
same dependency tree on any machine even though `Move.toml` names the `framework/testnet` branch.

## Repository layout

```
.
├── Move.toml                 # package manifest: agent_firewall, edition, Sui dependency, addresses
├── Move.lock                 # resolved dependency pins (Sui + MoveStdlib)
├── sources/
│   ├── agent_identity.move   # in scope
│   ├── spending_policy.move  # in scope
│   └── mock_usdc.move        # test fixture, out of scope
├── tests/
│   ├── agent_identity_tests.move    # 13 tests
│   └── spending_policy_tests.move   # 22 tests (incl. boundary cases)
├── docs/
│   ├── TEST_REPORT.md        # verbatim build and test output
│   ├── DELIVERY_INDEX.md     # Clause 2.3 requirement -> file map
│   ├── COVERAGE_MATRIX.md    # edge case -> test, or documented gap (G1–G10)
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

## Known limitations

Stated in full in `SPECIFICATION.md` §14. The two that matter most to an integrator:

1. `ApprovalProof` is an internal capability, **not** a Circle-verified signature. Sui has no
   ERC-20 allowance; only the same-PTB atomic gate makes a payment impossible without authorization.
2. `record_action` is permissionless, so reputation is self-reported. Documented limitation, planned
   to be closed in Q1 2027 by adding an `AdminCap` parameter.

Also: the legacy `check_and_update` does not consult the identity kill switch (use
`check_and_update_with_identity`), the daily window restarts on first use after expiry, and an unused
proof is not refunded.

## Out of scope

The Truslay SDK, the off-chain firewall service, the console, the deployment pipeline and the deployed
bytecode are not part of this review. The package address is `0x0`: nothing has been published, so no
on-chain object exists yet. Layer 7 anchoring is written by the payment path, not by these modules —
see [`docs/LAYER7_ANCHORING.md`](docs/LAYER7_ANCHORING.md).

## License

MIT (see [`LICENSE`](LICENSE)). Note that `Move.toml` declares `license = "BSL-1.1"`; the two should be
reconciled before distribution.

## Contact

Luis Guillermo Sanchez Jaramillo — Truslay — sanchezluis7984@gmail.com
