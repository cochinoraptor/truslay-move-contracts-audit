# Delivery Index — Clause 2.3 Mapping

Map of the HackenProof Clause 2.3 deliverables to the files that satisfy them, for Contract No.
23112026/01. Frozen code commit: `2309cafb6bea3fcad04b123d72f774f95e216ad5`.

## 1. Clause 2.3 requirements

| Clause 2.3 requirement | Repository location | What it contains | Status |
|---|---|---|---|
| **Subject materials** — the code under review | `sources/` | `agent_identity.move` (105 lines) and `spending_policy.move` (211 lines), byte-identical to the frozen commit; digests in `DELIVERY_CHECKLIST.md` §3.1 | Complete |
| **Business logic** — what the subject is meant to do | `BUSINESS_LOGIC.md` | User flow in six steps, business rules, three worked examples, platform integration (zkLogin identity, sponsored gas, USDC with six decimals, human-in-the-loop), and an explicit list of what this version does not do | Complete |
| **Technical documentation** — how the subject works | `SPECIFICATION.md` | Per-function specification for both modules: purpose, constants, structs, events, parameters, pre/post-conditions, abort codes; inter-contract flow; state invariants; access-control matrix; capability model; gas; upgradeability; dependency table; worked PTB example | Complete |
| **Tests** — evidence the subject behaves as documented | `tests/` + `docs/TEST_REPORT.md` | 23 Move unit tests (`agent_identity_tests.move` 6, `spending_policy_tests.move` 12, `boundary_tests.move` 5) and the verbatim output of the run: build exit 0, 23 passed / 0 failed, exit 0 | Complete |

## 2. Supporting artifacts

| Artifact | Path | Why the auditor needs it |
|---|---|---|
| Package manifest | `Move.toml` | Package name, `edition = "2024.beta"`, single `Sui` framework dependency, `truslay_contracts = "0x0"` (unpublished) |
| Dependency lock | `Move.lock` | Resolves the `framework/mainnet` branch to commit `e83d69069e4023cce4a2dcde2b9c74384418fee1`, so the audited source compiles against a fixed framework |
| Scope statement | `BUSINESS_LOGIC.md` §0 | States which platform layer is in scope (Layer 7 modules) and which is not (payment path) |
| Edge-case coverage | `docs/COVERAGE_MATRIX.md` | Each security-relevant edge case, the test that covers it, or the reason it does not apply |
| Layer 7 context | `docs/LAYER7_ANCHORING.md` | How `TransferApproved` and `Agent` feed the ledger-root anchor that the payment path writes |
| Entry point | `README.md` | Scope, frozen commit, digests, build and test commands, contact |
| Licence | `LICENSE` | MIT, so the auditor can review and quote the code |
| Delivery checklist | `DELIVERY_CHECKLIST.md` | Delivery-level checklist, scope boundary, known open items |
| Client's own findings | `AUDIT_FINDINGS_INTERNAL.md` | **Not part of the submission.** Kept in the repository as the client's remediation backlog; exclude it from the hand-off bundle so the review stays independent |

## 3. Reproducing the evidence

```bash
git checkout 2309cafb6bea3fcad04b123d72f774f95e216ad5
sha256sum sources/*.move     # must print the digests in DELIVERY_CHECKLIST.md §3.1
sui --version                # reference run: 1.84.2-fdbc1e0e2ed8
sui move build
sui move test                # reference run: 23 passed, 0 failed
```

## 4. Known inconsistencies in documents written before execution

`SPECIFICATION.md` §13.2 and `DELIVERY_CHECKLIST.md` §3.2 predate the first real build and state
that the tests were never executed and that 18 tests exist. Both statements are now out of date:

- the suite is 23 tests (the 18 original plus 5 boundary tests in `tests/boundary_tests.move`);
- all 23 pass against Sui 1.84.2, as recorded in `docs/TEST_REPORT.md`.

`docs/TEST_REPORT.md` is authoritative for build and test status. The two older documents were left
unmodified in this pass because the deliverable brief restricted changes to new files.
