# Truslay Agent Firewall — HackenProof Audit Scope

On-chain agent identity and spending controls for Truslay, packaged for the HackenProof audit of
Contract No. 23112026/01 (hProof OÜ). This branch also carries the remediation of the 10 findings in
the HackenProof Preliminary Report; see [`REMEDIATION_SUMMARY.md`](REMEDIATION_SUMMARY.md).

## Audit scope

| Path | Lines | Role |
|---|---|---|
| `sources/agent_identity.move` | 354 | `AgentRegistry`, `AgentIdentity` (shared): registration, metadata, reputation, one-way revocation, `AdminCap` |
| `sources/spending_policy.move` | 808 | `SpendingPolicy<T>` (shared) and `ApprovalProof`: per-tx / 24 h limits, allowlist, pause/revoke with admin-pause latch, atomic check, proof lifecycle |
| `sources/mock_usdc.move` | 55 | **Test fixture only** (`MOCK_USDC` one-time witness + `mint`). Out of audit scope. `mock_usdc` is a test-only module: `init` freezes `CoinMetadata` and `TreasuryCap` (the cap is locked, not burned), so no one can change the metadata or mint after deployment. Do not use this module in production. |

Only the two modules above are in scope. Everything else — the manifest, the tests and the
documentation — exists to support the review.

**Code state:** the `agent_firewall` package on branch `pre-mainnet/hackenproof-notes`, built from
tag `v1.0.0-audited` (`b51150c`). **This branch is post-audit hardening and is not part of the
audited tag**: it carries the HackenProof pre-mainnet notes 1–4 (time-bucketed ledger, allowlist
re-check at consume, `owner`-immutability rationale, `AdminCap` custody runbook). The frozen
state that was audited is `main` at
`3088b55ac794ddb4ab9c0c930f54b16e7f2a8590`. SHA-256 digests:

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `89cb20ce9a580c8addd992ebcaa2dd14e3f13466cd9261236953aeb67c598db2` |
| `sources/spending_policy.move` | `f4fdd223fb9c5643070b0ed4320cae1d8a4ae67a49c7462d5f1a9ab144942ce5` |
| `sources/mock_usdc.move` | `7560c8904b581b74305d2d6d0417cdfdbe48cb50923d682cc06af6f7f245bf88` |

## What the contracts do

They move **authorization**, never USDC. Two settlement paths:

- **Atomic gate** — `check_and_update` / `check_and_update_with_identity` is called in the same PTB as
  the `Coin<USDC>` split and transfer; an abort reverts the payment. `check_and_update` refuses to
  run on a policy that is bound to an identity (`EIdentityRequired`), so the kill switch cannot be
  skipped.
- **Approval proof** — `generate_approval_proof` mints an `ApprovalProof` receipt (budget debited at
  issuance, lifetime capped at 5 minutes). TRSLSCA-2: the receipt has `key` without `store` or `drop`, so
  the same PTB must consume it with `consume_approval_proof`. That call takes the policy and identity
  and aborts unless the proof belongs to that policy and the bound identity is active. A later
  transaction cannot use the proof.

The identity kill switch (`revoked`) is enforced on the identity-aware paths through
`agent_identity::assert_active`. Both objects are **shared**, which is what lets the agent act
autonomously and lets Truslay sponsor gas.

Binding is one-way. `bind_identity` requires the identity owner to equal the policy owner, and a
second, different identity aborts with `EAlreadyBound` (18): there is no rebind path. Operator
tooling must pass the identity object id, not only the agent address, so an identity that a stranger
registered for the same agent address cannot be selected.

## Build and test

Requirements: the Sui CLI, version 1.85 or newer. The package uses Move 2024
(`edition = "2024.beta"`). Verified here with `sui 1.85.2-e36218779b8c` on Windows x86-64.

```bash
sui --version
sui move build
sui move test
```

Expected result: build exit 0 (linter warnings only, no errors) and **61 unit tests passing,
0 failed**. The verbatim output of the reference run is in
[`docs/TEST_REPORT.md`](docs/TEST_REPORT.md).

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
│   ├── agent_identity_tests.move    # 16 tests
│   ├── spending_policy_tests.move   # 44 tests (incl. remediation and boundary cases)
│   └── mock_usdc_tests.move         # 1 test
├── docs/
│   ├── TEST_REPORT.md        # verbatim build and test output
│   ├── DELIVERY_INDEX.md     # Clause 2.3 requirement -> file map
│   ├── COVERAGE_MATRIX.md    # edge case -> test, or documented gap (G1–G10)
│   └── LAYER7_ANCHORING.md   # how these modules feed the Layer 7 ledger-root anchor
├── SPECIFICATION.md          # full technical specification, function by function
├── BUSINESS_LOGIC.md         # plain-language behaviour and platform context
├── OPERATIONS.md             # key custody: AdminCap in a multisig, rotation, incident checklist
├── DELIVERY_CHECKLIST.md     # delivery and verification checklist
├── REMEDIATION_SUMMARY.md    # the 10 HackenProof findings and their fixes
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
- Findings and fixes: [`REMEDIATION_SUMMARY.md`](REMEDIATION_SUMMARY.md).
- Key custody and incident handling: [`OPERATIONS.md`](OPERATIONS.md). In production the `AdminCap`
  must be held in a 3-of-5 multisig, never by one key.

## Known limitations

Stated in full in `SPECIFICATION.md` §14. The four that matter most to an integrator:

1. `ApprovalProof` is an in-PTB receipt, **not** a Circle-verified signature. Sui has no ERC-20
   allowance; only the same-PTB atomic gate makes a payment impossible without authorization.
2. `consume_approval_proof` re-checks the policy, the identity and (when `whitelist_required` is set)
   the allowlist, but not the budget. The consumer must still compare `proof_amount` and
   `proof_recipient` with the payment.
3. `record_action` accepts only the identity's owner or its agent, but reputation is still
   self-reported.
4. The global `AdminCap` is a centralized control point. In production, this capability will be held
   by a multisig or governance object to mitigate the risk of a single point of failure, as
   recommended by HackenProof. The rules — 3-of-5, hardware keys, rotation, fallback owner path — are
   in [`OPERATIONS.md`](OPERATIONS.md).

`policy.owner` is immutable: there is no `set_owner`. Operator rotation is done by creating a new
policy. This keeps the owner-gated pause path (`pause_policy_as_owner`) reliable, and it aligns with
the Q2 2027 RBAC roadmap.

The daily limit is a **rolling** 24 h window, not a fixed one. Every spend counts for exactly 24 h
from its own timestamp and then stops counting; there is no reset point. This is TRSLSCA-8 option 2
(sliding window), and it is the behavior `roll_window` and the window tests enforce.

Also: `set_limits` can lower `max_daily` below the current `window_spent`, which blocks spending
until the window rolls (fail closed).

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
