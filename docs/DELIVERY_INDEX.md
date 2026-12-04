# Delivery Index — Clause 2.3 Mapping

Map of the HackenProof Clause 2.3 deliverables to the files that satisfy them, for Contract No.
23112026/01.

Code state: the **`agent_firewall`** package (Move 2024). The audited sources are the working-tree
state; git `HEAD` is `295839d4dac7f174ee61081d1aef03e37b6355a9`, and the `agent_firewall` rewrite is
the uncommitted delta on top of it. Verified with `sui 1.85.2-e36218779b8c`: build exit 0, 35/35
tests passing.

## 1. Clause 2.3 requirements

| Clause 2.3 requirement | Repository location | What it contains | Status |
|---|---|---|---|
| **Subject materials** — the code under review | `sources/` | `agent_identity.move` (345 lines) and `spending_policy.move` (667 lines); `mock_usdc.move` (37 lines) is a test fixture and **out of audit scope**. SHA-256 digests in §3 | Complete |
| **Business logic** — what the subject is meant to do | `BUSINESS_LOGIC.md` | User flow, business rules, worked examples, platform integration (shared objects and sponsored gas, Circle USDC settlement, six decimals, human-in-the-loop), and an explicit list of what this version does not do | Complete |
| **Technical documentation** — how the subject works | `SPECIFICATION.md` | Per-function reference for both modules: purpose, constants, abort codes, structs, events, parameters, pre/post-conditions; the two settlement paths; inter-module calls; state invariants; access-control matrix; capability model; shared objects and sponsored transactions; Circle/PTB settlement; gas; upgradeability; dependency table; worked example; known limitations; verification record | Complete, rev. 4.0 |
| **Tests** — evidence the subject behaves as documented | `tests/` + `docs/TEST_REPORT.md` | 35 Move unit tests (`spending_policy_tests.move` 22, `agent_identity_tests.move` 13) and the verbatim run: build exit 0, 35 passed / 0 failed, exit 0, with `sui 1.85.2` | Complete |

## 2. Supporting artifacts

| Artifact | Path | Why the auditor needs it |
|---|---|---|
| Package manifest | `Move.toml` | Package name `agent_firewall`, `edition = "2024.beta"`, single `Sui` framework dependency (`rev = "framework/testnet"`), address `agent_firewall = "0x0"` (unpublished) |
| Dependency lock | `Move.lock` | Environment `testnet`; pins `Sui` and `MoveStdlib` to `25e8dad32548bef9386a084f45e5ef233817d81b`, so builds are reproducible |
| Scope statement | `BUSINESS_LOGIC.md` §0 | States which platform layer is in scope (the on-chain modules) and which is not (SDK, settlement, console, deployment) |
| Edge-case coverage | `docs/COVERAGE_MATRIX.md` | Each security-relevant edge case, the test that covers it, the 10 documented gaps (G1–G10), and the limitations that are behaviour rather than bugs |
| Layer 7 context | `docs/LAYER7_ANCHORING.md` | How the identity, policy and approval records feed the ledger-root anchor that the payment path writes |
| Entry point | `README.md` | Scope, build and test commands, layout, contact |
| Licence | `LICENSE` | MIT text in `LICENSE`; note that `Move.toml` declares `license = "BSL-1.1"`. The two disagree and should be reconciled before distribution |
| Delivery checklist | `DELIVERY_CHECKLIST.md` | Delivery-level checklist, scope boundary, known open items |
| Client's own findings | `AUDIT_FINDINGS_INTERNAL.md` | **Not part of the submission.** Kept as the client's remediation backlog; exclude it from the hand-off bundle so the review stays independent |

## 3. Reproducing the evidence

```bash
sha256sum sources/*.move     # must print the digests below
sui --version                # reference run: 1.85.2-e36218779b8c
sui move build               # exit 0, 19 linter warnings, 0 errors
sui move test                # exit 0, 35 passed, 0 failed
```

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `dab816fb8425c37f96de777df2bc94a217138722cb20e4d72e9674e27482f964` |
| `sources/spending_policy.move` | `40af34e236bb507a0713029120913a204b72b38cbe2888f83abc283e516b8d60` |
| `sources/mock_usdc.move` (fixture) | `12e3ced8c95f5e1c63a7fdb1d5a228de5e5c762f7052bee92e4776e43481e6c2` |

## 4. Documentation status after the final code state

The documents were rewritten for the delivered package. The earlier revision described a different
contract (`truslay_contracts`, `evaluate_transfer`, owned objects, 23 tests) and would have
mis-described the code under review. What changed:

- package name `truslay_contracts` → **`agent_firewall`** everywhere;
- `evaluate_transfer` → **`check_and_update`**, with its identity-aware sibling
  `check_and_update_with_identity`;
- new sections for the **`ApprovalProof`** capability (`generate_approval_proof`,
  `consume_approval_proof`, `expire_approval_proof`), **pause/unpause** (admin and owner paths),
  **`bind_identity`** and **`remove_recipient`**;
- **shared objects** and **sponsored transactions** documented as first-class design decisions;
- the **Circle USDC architecture** stated plainly: the contracts generate authorization, they never
  transfer USDC;
- the **PTB atomic gate** documented as the only on-chain enforcement, with the proof path as an
  attestation a settlement service chooses to honour;
- test count **23 → 35** (22 + 13), and the reference run moved to `sui 1.85.2-e36218779b8c`;
- the two known caveats recorded: `ApprovalProof` is an internal capability, not a Circle-verified
  signature; `record_action` is permissionless (documented limitation, `AdminCap` parameter planned
  for Q1 2027).

`docs/TEST_REPORT.md` is authoritative for build and test output; `SPECIFICATION.md` §12 and
`DELIVERY_CHECKLIST.md` §3 summarise it and link to it.
