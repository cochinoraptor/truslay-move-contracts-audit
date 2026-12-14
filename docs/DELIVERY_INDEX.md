# Delivery Index — Clause 2.3 Mapping

Map of the HackenProof Clause 2.3 deliverables to the files that satisfy them, for Contract No.
23112026/01.

Code state: the **`agent_firewall`** package (Move 2024) on branch `pre-mainnet/hackenproof-notes`,
built from tag `v1.0.0-audited` (`b51150c`). **This branch is post-audit hardening and is not part of
the audited tag**: it carries the HackenProof pre-mainnet notes 1–4 (time-bucketed ledger, allowlist
re-check at consume, `owner`-immutability rationale, `AdminCap` custody runbook). The
audited baseline is `main` at `3088b55`. Verified with `sui 1.85.2-e36218779b8c`: build exit 0,
61/61 tests passing.

## 1. Clause 2.3 requirements

| Clause 2.3 requirement | Repository location | What it contains | Status |
|---|---|---|---|
| **Subject materials** — the code under review | `sources/` | `agent_identity.move` (354 lines) and `spending_policy.move` (808 lines); `mock_usdc.move` (55 lines) is a test fixture and **out of audit scope**. `mock_usdc` is a test-only module: its `CoinMetadata` and `TreasuryCap` are frozen in `init` (the cap is locked, not burned), so no one can change the metadata or mint after deployment. Do not use it in production. SHA-256 digests in §3 | Complete |
| **Business logic** — what the subject is meant to do | `BUSINESS_LOGIC.md` | User flow, business rules, worked examples, platform integration (shared objects and sponsored gas, Circle USDC settlement, six decimals, human-in-the-loop), and an explicit list of what this version does not do | Complete |
| **Technical documentation** — how the subject works | `SPECIFICATION.md` | Per-function reference for both modules: purpose, constants, abort codes, structs, events, parameters, pre/post-conditions; the two settlement paths; inter-module calls; state invariants; access-control matrix; capability model; shared objects and sponsored transactions; Circle/PTB settlement; gas; upgradeability; dependency table; worked example; known limitations; verification record | Complete, rev. 4.9 |
| **Tests** — evidence the subject behaves as documented | `tests/` + `docs/TEST_REPORT.md` | 61 Move unit tests (`spending_policy_tests.move` 44, `agent_identity_tests.move` 16, `mock_usdc_tests.move` 1) and the verbatim run: build exit 0, 61 passed / 0 failed, exit 0, with `sui 1.85.2` | Complete |
| **Remediation** — the 10 findings of the Preliminary Report | `REMEDIATION_SUMMARY.md` | One row per finding (TRSLSCA-1 … TRSLSCA-10) with the fix, the commit and the evidence; behaviour notes for integrators; residual notes | Complete, not part of the independent review bundle |

## 2. Supporting artifacts

| Artifact | Path | Why the auditor needs it |
|---|---|---|
| Package manifest | `Move.toml` | Package name `agent_firewall`, `edition = "2024.beta"`, single `Sui` framework dependency (`rev = "framework/testnet"`), address `agent_firewall = "0x0"` (unpublished) |
| Dependency lock | `Move.lock` | Environment `testnet`; pins `Sui` and `MoveStdlib` to `25e8dad32548bef9386a084f45e5ef233817d81b`, so builds are reproducible |
| Scope statement | `BUSINESS_LOGIC.md` §0 | States which platform layer is in scope (the on-chain modules) and which is not (SDK, settlement, console, deployment) |
| Edge-case coverage | `docs/COVERAGE_MATRIX.md` | Each security-relevant edge case, the test that covers it, the open gaps, and the limitations that are behaviour rather than bugs |
| Layer 7 context | `docs/LAYER7_ANCHORING.md` | How the identity, policy and approval records feed the ledger-root anchor that the payment path writes |
| Entry point | `README.md` | Scope, build and test commands, layout, contact |
| Licence | `LICENSE` | MIT text in `LICENSE`; note that `Move.toml` declares `license = "BSL-1.1"`. The two disagree and should be reconciled before distribution |
| Operations runbook | `OPERATIONS.md` | Key custody: the `AdminCap` must be held in a 3-of-5 multisig in production, key rotation, incident checklist |
| Delivery checklist | `DELIVERY_CHECKLIST.md` | Delivery-level checklist, scope boundary, known open items |
| Client's own findings | `AUDIT_FINDINGS_INTERNAL.md` | **Not part of the submission.** Kept as the client's remediation backlog; exclude it from the hand-off bundle so the review stays independent |

## 3. Reproducing the evidence

```bash
sha256sum sources/*.move     # must print the digests below
sui --version                # reference run: 1.85.2-e36218779b8c
sui move build               # exit 0, linter warnings only, 0 errors
sui move test                # exit 0, 61 passed, 0 failed
```

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `89cb20ce9a580c8addd992ebcaa2dd14e3f13466cd9261236953aeb67c598db2` |
| `sources/spending_policy.move` | `f4fdd223fb9c5643070b0ed4320cae1d8a4ae67a49c7462d5f1a9ab144942ce5` |
| `sources/mock_usdc.move` (fixture) | `7560c8904b581b74305d2d6d0417cdfdbe48cb50923d682cc06af6f7f245bf88` |

## 4. Documentation status after the final code state

The documents were rewritten for the delivered package and then aligned with the remediation branch.
The earlier revision described a different contract (`truslay_contracts`, `evaluate_transfer`, owned
objects, 23 tests) and would have mis-described the code under review. What changed:

- package name `truslay_contracts` → **`agent_firewall`** everywhere;
- `evaluate_transfer` → **`check_and_update`**, with its identity-aware sibling
  `check_and_update_with_identity`;
- new sections for the **`ApprovalProof`** capability (`generate_approval_proof`,
  `consume_approval_proof`), with the policy/identity checks inside `consume_approval_proof` itself
  (TRSLSCA-1) and the atomic in-PTB receipt model (TRSLSCA-2);
  **pause/unpause** (admin and owner paths) with the admin-pause latch (TRSLSCA-3),
  the fail-closed legacy gate (TRSLSCA-4), the removal of the unused `governor` field,
  `governor()` view and `ENotAdmin` constant (TRSLSCA-6), and the `u128` lifetime total
  with its guard removed (TRSLSCA-7),
  **`bind_identity`** and **`remove_recipient`**;
- **shared objects** and **sponsored transactions** documented as first-class design decisions;
- the **Circle USDC architecture** stated plainly: the contracts generate authorization, they never
  transfer USDC;
- the **PTB atomic gate** documented as the only on-chain enforcement, with the proof path as an
  atomic in-PTB receipt that cannot be used in a later transaction;
- the **rolling 24 h ledger**, the 5-minute proof cap, the policy/identity re-checks at settlement
  and the fail-closed legacy gate documented as the current behaviour;
- test count **23 → 61** (44 + 16 + 1), and the reference run moved to
  `sui 1.85.2-e36218779b8c`;
- the HackenProof pre-mainnet notes 1–4 added after the tag: the time-bucketed 24 h ledger, the
  allowlist re-check at consume, the `policy.owner`-immutability decision, and `OPERATIONS.md`
  (`AdminCap` custody in a multisig). No `.move` file changed for notes 3 and 4.

`docs/TEST_REPORT.md` is authoritative for build and test output; `SPECIFICATION.md` §12 and
`DELIVERY_CHECKLIST.md` §3 summarise it and link to it.
