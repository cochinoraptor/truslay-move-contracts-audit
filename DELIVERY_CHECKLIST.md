# Delivery Checklist — HackenProof Audit

**Engagement:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo — Truslay (Colombia)
**Auditor:** hProof OÜ (Estonia), rep. Dmytro Matviiv
**Repository:** `github.com/cochinoraptor/truslay-move-contracts-audit`
**Package:** `agent_firewall` — Sui Move 2024
**Code state:** branch `pre-mainnet/hackenproof-notes`, built from tag `v1.0.0-audited` (`b51150c`).
**This branch is post-audit hardening and is not part of the audited tag**: it adds the HackenProof
pre-mainnet note 2 allowlist re-check at consume. The frozen state that was audited is `main` at
`3088b55ac794ddb4ab9c0c930f54b16e7f2a8590`.
**Documentation revision:** 5.0 — aligned with the remediated code (package rename, two authorization
paths, the atomic in-PTB `ApprovalProof` receipt with policy/identity re-checks, pause/unpause,
`bind_identity`, `remove_recipient`, shared objects and sponsored transactions, Circle settlement
model, time-bucketed 24 h ledger (note 1), the note 2 allowlist re-check at consume, the note 3
`owner`-immutability decision and the note 4 custody runbook in `OPERATIONS.md`, 61 tests).

**Status:** all 61 tests passing — `sui move build` exit 0, `sui move test` exit 0, verified with Sui
CLI 1.85.2 (`sui 1.85.2-e36218779b8c`).

---

## 1. Deliverable checklist

- [x] **Complete source code** — `sources/spending_policy.move` (808 lines) and
      `sources/agent_identity.move` (354 lines), plus `sources/mock_usdc.move` (55 lines, test fixture,
      out of scope). SHA-256 recorded in §3.1.
- [x] **`Move.toml` with dependencies** — `name = "agent_firewall"`, `edition = "2024.beta"`,
      `license = "BSL-1.1"`, single `Sui` framework dependency (`rev = "framework/testnet"`), address
      `agent_firewall = "0x0"` (unpublished).
- [x] **`SPECIFICATION.md` complete (rev. 5.0)** — purpose, constants, abort codes, structs with
      abilities, events with fields, every public function with parameters/pre-/post-conditions, the
      two settlement paths, the `ApprovalProof` lifecycle including the atomic in-PTB receipt and the policy/identity re-checks,
      pause/revoke paths, `bind_identity`, `remove_recipient`, inter-module calls, state invariants,
      access-control matrix, capability model, shared objects and sponsored transactions, Circle USDC
      architecture, gas, upgradeability, dependencies, build/version, worked example, known
      limitations, verification record.
- [x] **Unit tests included and passing** — `tests/spending_policy_tests.move` (44 tests),
      `tests/agent_identity_tests.move` (16 tests) and `tests/mock_usdc_tests.move` (1 test),
      **61 in total**, written against `sui::test_scenario` + `#[test_only]` clock helpers;
      **61 passed, 0 failed** with `sui 1.85.2-e36218779b8c` (§3.2, `docs/TEST_REPORT.md`).
- [x] **`BUSINESS_LOGIC.md` in plain language (rev. 2.9)** — user flow, business rules, three worked
      examples, SDK/settlement integration, platform context (shared objects and sponsored gas, Circle
      USDC with six decimals, human-in-the-loop), and an explicit list of what this version does not do.
- [x] **No secrets or hardcoded credentials** — no keys, tokens, mnemonics, endpoints or private RPC
      URLs in the tree. This version stores no API-key hash at all.
- [x] **No undocumented external dependencies** — only the Sui framework and the Move standard library
      (`std::string`, `std::vector`, `sui::clock`, `sui::event`, `sui::object`, `sui::transfer`,
      `sui::tx_context`). No oracles, no off-chain services, no third-party packages.
- [x] **Clean repository** — the working tree is clean and every change is committed on
      `remediation/hackenproof-2026`, so the review maps to a fixed commit.
- [x] **Repository scope isolation (Move only)** — sources, tests, `Move.toml`, `Move.lock`, `LICENSE`,
      `.gitignore` and Markdown. No TypeScript, JavaScript, `node_modules/`, package manifests,
      YAML/HTML/CSS or build output anywhere in the tree (the `build/` directory is ignored).
- [ ] **Internal findings register** — `AUDIT_FINDINGS_INTERNAL.md` exists for the client's remediation
      backlog. **Not part of the auditor submission** (§4).

---

## 2. File inventory

| Path | Purpose | Status |
|---|---|---|
| `Move.toml` | Package manifest, framework dependency, edition | updated for `agent_firewall` |
| `Move.lock` | Resolved dependency graph; pins `Sui` + `MoveStdlib` to `25e8dad32548bef9386a084f45e5ef233817d81b` (env `testnet`) | present |
| `sources/agent_identity.move` | Registry, identity, metadata, reputation, revocation, `AdminCap` (354 lines) | in scope |
| `sources/spending_policy.move` | Policy, limits, rolling window, allowlist, pause/revoke, atomic check, `ApprovalProof` (808 lines) | in scope |
| `sources/mock_usdc.move` | `MOCK_USDC` test currency (55 lines) | test fixture, out of scope |
| `tests/agent_identity_tests.move` | Identity unit tests (16) | supporting evidence |
| `tests/spending_policy_tests.move` | Policy unit tests (44, incl. remediation and boundary cases) | supporting evidence |
| `tests/mock_usdc_tests.move` | Freeze test for the mock currency (1) | supporting evidence |
| `SPECIFICATION.md` | Technical specification | rev. 5.0 |
| `BUSINESS_LOGIC.md` | Plain-language behaviour | rev. 2.9 |
| `OPERATIONS.md` | Key custody: `AdminCap` in a 3-of-5 multisig, rotation, incident checklist | new |
| `DELIVERY_CHECKLIST.md` | This document | rev. 5.0 |
| `REMEDIATION_SUMMARY.md` | The 10 HackenProof findings and their fixes | current |
| `AUDIT_FINDINGS_INTERNAL.md` | Internal findings/status register, **not submitted** | rev. 2.1 |
| `README.md` | Entry point: scope, digests, commands, layout | updated |
| `LICENSE` | MIT licence (note: `Move.toml` declares BSL-1.1 — reconcile) | present |
| `.gitignore` | Excludes `build/` | present |
| `docs/TEST_REPORT.md` | Verbatim `sui --version` / `build` / `test` output for the 61 tests | updated |
| `docs/COVERAGE_MATRIX.md` | Edge cases: tests, gaps G1–G10, limitations | updated |
| `docs/DELIVERY_INDEX.md` | Clause 2.3 → artefact map | updated |
| `docs/LAYER7_ANCHORING.md` | Layer-7 anchoring boundary | updated |

> **Layout note.** The Move modules live in `sources/`, which is the layout the Sui package manager
> requires: `sui move build` and `sui move test` only compile modules from `sources/` and `tests/`.

---

## 3. Verification status

### 3.1 Code immutability

The audited modules were not edited during the documentation pass.

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `89cb20ce9a580c8addd992ebcaa2dd14e3f13466cd9261236953aeb67c598db2` |
| `sources/spending_policy.move` | `f4fdd223fb9c5643070b0ed4320cae1d8a4ae67a49c7462d5f1a9ab144942ce5` |
| `sources/mock_usdc.move` | `7560c8904b581b74305d2d6d0417cdfdbe48cb50923d682cc06af6f7f245bf88` |

Reproduce with `sha256sum sources/*.move`.

### 3.2 Checks performed

| Item | Method | Result |
|---|---|---|
| Source digests | `sha256sum` before/after the documentation pass | identical |
| `.move` / `Move.toml` / `Move.lock` untouched | `git status` | no change from the documentation pass |
| Secrets / credentials scan | manual review of both modules and `Move.toml` | none found |
| External dependencies limited to the Sui framework | `Move.toml` review | confirmed |
| **Build** | `sui move build` with `sui 1.85.2-e36218779b8c` | **exit 0** — no errors; 18 linter warnings (19 before the TRSLSCA-6 deletion removed `WC09011`) |
| **Unit tests executed** | `sui move test` with `sui 1.85.2-e36218779b8c` | **61 passed, 0 failed** — `Test result: OK. Total tests: 61; passed: 61; failed: 0`, exit 0 |
| Test-harness fix | two `EC04007` incompatible-type errors in `tests/spending_policy_tests.move` (admin cap of the wrong module) | fixed inside `tests/` only; the two `AdminCap` structs were not merged |
| Source digests after the run | `sha256sum sources/*.move` | identical to §3.1 |

Full verbatim output and the framework commit: [`docs/TEST_REPORT.md`](docs/TEST_REPORT.md).

```bash
sui --version   # 1.85.2-e36218779b8c
sui move build
sui move test
```

### 3.3 Repository content audit (scope isolation)

| Path | Type | Scope |
|---|---|---|
| `sources/spending_policy.move`, `sources/agent_identity.move` | Move modules | **In scope** |
| `sources/mock_usdc.move` | Move test fixture | Out of scope, documented |
| `Move.toml`, `Move.lock` | Move manifest + lockfile | In scope (build configuration) |
| `tests/*.move` (3 files) | Move test modules | Supporting evidence, not audited |
| `*.md` (root, 6 files) + `docs/*.md` (4 files) | Markdown | Documentation |
| `LICENSE`, `.gitignore` | Plain text | Documentation / build configuration |

No code file falls outside those categories: the repository is Move-only, and the rest of the Truslay
platform lives in separate repositories.

---

## 4. Scope boundary

- **In scope:** `sources/spending_policy.move`, `sources/agent_identity.move`, and the package
  manifest.
- **Out of scope:** `sources/mock_usdc.move` (test fixture), the Truslay SDK, the off-chain firewall
  service, the settlement service, the console, the deployment pipeline (Dokploy), and the deployed
  bytecode — the package is unpublished (`agent_firewall = "0x0"`).
- **Remediation:** this branch carries the fixes for the 10 findings of the Preliminary Report, one
  commit per finding plus tests and documentation. `REMEDIATION_SUMMARY.md` maps each finding to its
  fix and commit.
- **`AUDIT_FINDINGS_INTERNAL.md` is not part of the submission.** It exists so the client has a
  remediation backlog; sending it to the auditor would anchor the review.

---

## 5. Known open items before mainnet

1. **Framework revision not pinned in the manifest.** `Move.toml` uses `rev = "framework/testnet"`, a
   branch. `Move.lock` pins `25e8dad3…d81b`, so lockfile-honouring builds are reproducible, but the
   next resolution is unconstrained.
2. **Package address is `0x0`.** The real address is assigned at `sui client publish`; no
   `Published.toml` exists.
3. **No upgrade policy chosen.** The `UpgradeCap` disposition (multisig + timelock, or burn) must be
   decided before publishing (`SPECIFICATION.md` §10).
4. **Unbound policies have no identity.** `check_and_update` fails closed on a bound policy, but a
   policy that is never bound never consults an identity. Bind every production policy and use
   `check_and_update_with_identity`.
5. **`record_action` accepts only the identity owner or its agent.** Reputation remains self-reported
   (INT-016, closed by TRSLSCA-5).
6. **A proof is not a Circle-verified signature.** Only the same-PTB atomic gate restricts payment
   (INT-017). Settlement must pass the policy and identity to `consume_approval_proof`.
7. **Nine untested branches.** `docs/COVERAGE_MATRIX.md` §7 lists the open gaps (G6 is now closed).
8. **Licence mismatch.** `LICENSE` is MIT; `Move.toml` declares BSL-1.1.

---

## 6. Documentation pass record

### 6.1 Alignment with the remediated code (2026-12-14)

Updated every Markdown artifact to match branch `remediation/hackenproof-2026`. No `.move` file,
`Move.toml`, `Move.lock` or test file was modified.

### 6.2 TRSLSCA-1 settlement re-checks (2026-12-14)

Documented the implemented TRSLSCA-1 fix: code 14 is `EValidityTooLong`; `consume_approval_proof`
and `proof_is_valid` take `&SpendingPolicy<T>` and `&AgentIdentity` and run the five checks;
`consume_approval_proof_checked` was removed. Test count is 58. Updated `SPECIFICATION.md`,
`README.md`, `BUSINESS_LOGIC.md`, `docs/COVERAGE_MATRIX.md`, `docs/DELIVERY_INDEX.md`,
`REMEDIATION_SUMMARY.md`, `docs/TEST_REPORT.md` and this checklist. No `.move` file changed.

| Document | Change |
|---|---|
| `README.md` | New digests, line counts, 58 tests, atomic proof receipt with policy/identity re-checks, fail-closed legacy gate, rolling window |
| `SPECIFICATION.md` | Rev. 4.3: `ApprovalProof` `key` only; `EValidityTooLong`; abort codes 14–19 and `ENotAuthorized`; constants; `bind_identity` owner/already-bound checks; admin-pause flag; `EIdentityRequired`; rolling window; 58 tests; counted objects |
| `BUSINESS_LOGIC.md` | Rev. 2.3: rolling 24 h budget, owner-match binding, in-PTB settlement re-checks, fail-closed legacy gate |
| `DELIVERY_CHECKLIST.md` | Rev. 4.3: commit, digests, line counts, 58 tests, clean tree, open items |
| `docs/TEST_REPORT.md` | New run: 58 tests, current digests and warning set |
| `docs/COVERAGE_MATRIX.md` | Remediation paths marked Tested; G6 closed; G10 narrowed; limitations updated |
| `docs/DELIVERY_INDEX.md` | New commit, digests, line counts, 58 tests, remediation row |
| `docs/LAYER7_ANCHORING.md` | `ApprovalProof` abilities and settlement re-checks |
| `AUDIT_FINDINGS_INTERNAL.md` | Status of INT-001a and INT-006 against the remediated code; counts |
| `REMEDIATION_SUMMARY.md` | Verified against the final code |

### 6.3 TRSLSCA-2 atomic receipt (2026-12-14)

Implemented option (b): deleted `expire_approval_proof` and `transfer_approval_proof`, removed the
`ApprovalProofExpired` event, and removed `store` from `ApprovalProof` so the proof cannot leave its
PTB. Documentation now states that the proof is an atomic, in-PTB receipt. The transfer test was
deleted; the three TRSLSCA-1 settlement tests now mint and consume in one PTB. Test count is 58.

### 6.4 TRSLSCA-6 dead-code removal (2026-12-14)

Deleted the unused `AgentRegistry.governor` field, the `governor()` view and the `ENotAdmin` constant
from `sources/agent_identity.move`: `-11` lines (365 → 354) and one warning (`WC09011`) fewer. `AdminCap`
still has `key, store`. The new SHA-256 is in §3.1. Documentation now records the
operational mitigation: the global `AdminCap` is a centralized control point, and in production it will
be held by a multisig or governance object, as recommended by HackenProof. Test count stays 58; no test
referenced the removed items.

### 6.5 TRSLSCA-7 `u128` lifetime total (2026-12-14)

Widened `SpendingPolicy.total_spent` to `u128` and changed the debit to `policy.total_spent +
(amount as u128)`; the `ESpendOverflow` guard and constant (16) were deleted. Codes 17–19 keep their
numbers and 16 is a gap. The view `total_spent()` now returns `u128` (ABI change for integrators).
`set_totals_for_testing` takes `u128`. `spend_overflow_aborts` was deleted and replaced by
`total_spent_widens_past_u64_max` and `total_spent_accumulates_across_windows`. Test count 57 → 58
(41 policy + 16 identity + 1 mock). New SHA-256 and line count (796) in section 3.1.

### 6.6 TRSLSCA-8 documentation alignment (2026-12-14)

No code change. The branch already uses the report's option 2 (sliding window, `baa01d8`), so the
documentation was aligned to it: `SPECIFICATION.md` §14.4, `README.md`, `BUSINESS_LOGIC.md`,
`docs/COVERAGE_MATRIX.md` §1.1 and the TRSLSCA-8 row of `REMEDIATION_SUMMARY.md` now state
explicitly that the window is rolling with no reset point, and that option 1 ("keep the fixed window
as documented") does not apply. Test count stays 58; `sources/` and `tests/` are unchanged.

### 6.7 TRSLSCA-9 binding hardening (2026-12-14)

No contract code change. `bind_identity` already enforces the report's three requirements (owner
equality, `!identity_bound` for a different id, `assert_active`); the check is present since `94785ba`.
The optional `admin rebind_identity` was **not added**: one-way binding is stricter, because it removes
every path that could replace a bound or revoked identity and adds no privileged entry point. The
operator rule "bind by object id" is now in `README.md`, `SPECIFICATION.md` §2.7 and `BUSINESS_LOGIC.md`.
Added `bind_identity_rejects_revoked_identity` (closes coverage gap G9). Test count 58 → 59
(42 policy + 16 identity + 1 mock). No `sources/` file changed; digest and line count unchanged.

### 6.9 HackenProof pre-mainnet note 1 (2026-12-14, branch `pre-mainnet/hackenproof-notes`)

**Not part of the audited tag `v1.0.0-audited`.** `record_spend` no longer merges the two front
entries. Spends are grouped into buckets of `BUCKET_MS` (`DAY_MS / MAX_SPEND_ENTRIES` = 1,350,000 ms =
22.5 min), each stamped with the bucket END, so `MAX_SPEND_ENTRIES` (64, unchanged) buckets cover one
day. The timestamp of an amount never moves, so a busy agent is not starved by a merged entry that
stays fresh. The over-count is at most one bucket and is fail-closed. Test count 60 → 61 (44 policy +
16 identity + 1 mock); new test `ledger_handles_more_than_64_spends_in_a_window`, which aborts with
`EExceedsDaily` (3) on the old merge and passes now. `spending_policy.move` is 808 lines with SHA-256
`f4fdd223…44942ce5`. One existing test timing moved by one bucket (`total_spent_accumulates_across_windows`),
because a spend can count up to `BUCKET_MS` longer.

### 6.10 HackenProof pre-mainnet note 2 (2026-12-14, branch `pre-mainnet/hackenproof-notes`)

**Not part of the audited tag `v1.0.0-audited`.** `consume_approval_proof` now re-reads the allowlist
when `policy.whitelist_required` is set and aborts with `ERecipientNotAllowed` (4) if the proof's
recipient left the list after issuance. `proof_is_valid` returns `false` in the same case, so the view
matches the consume. No new abort code, no renumbering. Test count 59 → 60 (43 policy + 16 identity +
1 mock); new test `consume_rejects_recipient_removed_after_issue`. `spending_policy.move` is now 806
lines with SHA-256 `7dd95af9…21fa245`. Updated `SPECIFICATION.md`, `README.md`, `BUSINESS_LOGIC.md`,
`docs/COVERAGE_MATRIX.md`, `docs/DELIVERY_INDEX.md`, `docs/TEST_REPORT.md` and this checklist.

### 6.11 HackenProof pre-mainnet notes 3 and 4 (2026-12-14, branch `pre-mainnet/hackenproof-notes`)

**Not part of the audited tag `v1.0.0-audited`. No `.move` file changed.**

- **Note 3 (design decision, documentation only):** `SPECIFICATION.md` §14.7 and `BUSINESS_LOGIC.md`
  state that `policy.owner` is strictly immutable, to guarantee the integrity of the kill switch, and
  that operator rotation is done by creating a new policy. Both cite the Q2 2027 RBAC roadmap. No
  `set_owner` was added.
- **Note 4 (custody, documentation only):** new root file `OPERATIONS.md` states that in production the
  `AdminCap` MUST be held in a multisig (for example a Gnosis Safe), with guidelines: 3-of-5
  threshold, hardware key storage, key rotation, the owner pause path as fallback, `UpgradeCap`
  custody, and an incident checklist.
- Updated `README.md`, `SPECIFICATION.md` (rev. 5.0), `BUSINESS_LOGIC.md` (rev. 2.9),
  `docs/DELIVERY_INDEX.md` and this checklist. Test count stays 61; digests and line counts unchanged.

### 6.8 TRSLSCA-10 verification (2026-12-14)

No code change. `mock_usdc` already implements the report's second option: `init` freezes
`CoinMetadata` and `TreasuryCap`. A frozen cap is locked, because `coin::mint` needs
`&mut TreasuryCap` and no mutable reference can exist after `init`. The burn option does not apply:
`coin::destroy_treasury_cap` is absent from this framework revision (pinned at `25e8dad`), and
`TreasuryCap` has no `drop`. The @0x0 black-hole transfer was rejected: the freeze is stronger. The
documentation now carries the test-only warning: `mock_usdc` is a test-only module, do not use it in
production. Test count stays 59; `sources/` and `tests/` are unchanged (`mock_usdc.move` 55 lines,
SHA-256 `7560c890…f245bf88`).

### 6.2 Original rewrite (2026-12-04)

Rewrote the documentation for the `agent_firewall` state: package rename, `check_and_update` /
`check_and_update_with_identity` replacing `evaluate_transfer`, the `ApprovalProof` system,
pause/unpause, `bind_identity`, `remove_recipient`, shared objects, sponsored transactions, Circle
USDC settlement, PTB atomic gate, invariants, abort codes and known limitations.

---

## 7. Sign-off

| Role | Name | Date | Reference |
|---|---|---|---|
| Client / delivery | Luis Guillermo Sanchez Jaramillo (Truslay) | 2026-12-14 | Contract No. 23112026/01 |
| Auditor | hProof OÜ — Dmytro Matviiv | — | — |

**Terms recap:** $1,020 USD, 100% prepaid (Clause 1.3); 2 business days of audit, 10 days for
remediation, 16 hours for the remediation check.

---

*Document version 5.0 — describes branch `pre-mainnet/hackenproof-notes` (post-audit hardening, not part of tag `v1.0.0-audited`), aligned with the remediated `agent_firewall` package (61 tests, `sui 1.85.2`).
Revision 1.4 described `truslay_contracts` at `2309caf` with 23 tests.*
