# Delivery Checklist — HackenProof Audit

**Engagement:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo — Truslay (Colombia)
**Auditor:** hProof OÜ (Estonia), rep. Dmytro Matviiv
**Repository:** `github.com/cochinoraptor/truslay-move-contracts-audit`
**Package:** `agent_firewall` — Sui Move 2024
**Code state:** the `agent_firewall` package in this working tree. git `HEAD` is
`295839d4dac7f174ee61081d1aef03e37b6355a9`; the `agent_firewall` rewrite (package name, both modules,
manifest, tests) is the uncommitted delta on top of it.
**Documentation revision:** 4.0 — rewritten for the final code state (package rename, two settlement
paths, `ApprovalProof`, pause/unpause, `bind_identity`, `remove_recipient`, shared objects and
sponsored transactions, Circle settlement model, 35 tests).

**Status:** all 35 tests passing — `sui move build` exit 0, `sui move test` exit 0, verified with Sui
CLI 1.85.2 (`sui 1.85.2-e36218779b8c`).

---

## 1. Deliverable checklist

- [x] **Complete source code** — `sources/spending_policy.move` (667 lines) and
      `sources/agent_identity.move` (345 lines), plus `sources/mock_usdc.move` (37 lines, test fixture,
      out of scope). SHA-256 recorded in §3.1.
- [x] **`Move.toml` with dependencies** — `name = "agent_firewall"`, `edition = "2024.beta"`,
      `license = "BSL-1.1"`, single `Sui` framework dependency (`rev = "framework/testnet"`), address
      `agent_firewall = "0x0"` (unpublished).
- [x] **`SPECIFICATION.md` complete (rev. 4.0)** — purpose, constants, abort codes, structs with
      abilities, events with fields, every public function with parameters/pre-/post-conditions, the
      two settlement paths, the `ApprovalProof` lifecycle, pause/revoke paths, `bind_identity`,
      `remove_recipient`, inter-module calls, state invariants (12 that hold, 7 boundaries that are
      not invariants), access-control matrix, capability model, shared objects and sponsored
      transactions, Circle USDC architecture, gas, upgradeability, dependencies, build/version,
      worked example, known limitations, verification record.
- [x] **Unit tests included and passing** — `tests/spending_policy_tests.move` (22 tests) and
      `tests/agent_identity_tests.move` (13 tests), **35 in total**, written against
      `sui::test_scenario` + `#[test_only]` clock helpers; **35 passed, 0 failed** with
      `sui 1.85.2-e36218779b8c` (§3.2, `docs/TEST_REPORT.md`).
- [x] **`BUSINESS_LOGIC.md` in plain language (rev. 2.0)** — user flow, business rules, three worked
      examples, SDK/settlement integration, platform context (shared objects and sponsored gas, Circle
      USDC with six decimals, human-in-the-loop), and an explicit list of what this version does not do.
- [x] **No secrets or hardcoded credentials** — no keys, tokens, mnemonics, endpoints or private RPC
      URLs in the tree. This version stores no API-key hash at all.
- [x] **No undocumented external dependencies** — only the Sui framework and the Move standard library
      (`std::string`, `std::vector`, `sui::clock`, `sui::event`, `sui::object`, `sui::transfer`,
      `sui::tx_context`). No oracles, no off-chain services, no third-party packages.
- [ ] **Clean repository** — **not met**: the working tree carries the `agent_firewall` rewrite and the
      documentation update as uncommitted changes. They should be committed before hand-off so the
      audit maps to a fixed commit.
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
| `sources/agent_identity.move` | Registry, identity, metadata, reputation, revocation, `AdminCap` (345 lines) | in scope |
| `sources/spending_policy.move` | Policy, limits, allowlist, pause/revoke, atomic check, `ApprovalProof` (667 lines) | in scope |
| `sources/mock_usdc.move` | `MOCK_USDC` test currency | test fixture, out of scope |
| `tests/agent_identity_tests.move` | Identity unit tests (13) | supporting evidence |
| `tests/spending_policy_tests.move` | Policy unit tests (22, incl. boundary cases) | supporting evidence |
| `SPECIFICATION.md` | Technical specification | rev. 4.0 |
| `BUSINESS_LOGIC.md` | Plain-language behaviour | rev. 2.0 |
| `DELIVERY_CHECKLIST.md` | This document | rev. 4.0 |
| `AUDIT_FINDINGS_INTERNAL.md` | Internal findings/status register, **not submitted** | rev. 2.0 |
| `README.md` | Entry point: scope, digests, commands, layout | updated |
| `LICENSE` | MIT licence (note: `Move.toml` declares BSL-1.1 — reconcile) | present |
| `.gitignore` | Excludes `build/` | present |
| `docs/TEST_REPORT.md` | Verbatim `sui --version` / `build` / `test` output for the 35 tests | rewritten |
| `docs/COVERAGE_MATRIX.md` | 50 edge cases: tests, gaps G1–G10, limitations | rewritten |
| `docs/DELIVERY_INDEX.md` | Clause 2.3 → artefact map | rewritten |
| `docs/LAYER7_ANCHORING.md` | Layer-7 anchoring boundary | updated |

> **Layout note.** The Move modules live in `sources/`, which is the layout the Sui package manager
> requires: `sui move build` and `sui move test` only compile modules from `sources/` and `tests/`.

---

## 3. Verification status

### 3.1 Code immutability

The audited modules were not edited during the documentation pass.

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `dab816fb8425c37f96de777df2bc94a217138722cb20e4d72e9674e27482f964` |
| `sources/spending_policy.move` | `40af34e236bb507a0713029120913a204b72b38cbe2888f83abc283e516b8d60` |
| `sources/mock_usdc.move` | `12e3ced8c95f5e1c63a7fdb1d5a228de5e5c762f7052bee92e4776e43481e6c2` |

Reproduce with `sha256sum sources/*.move`.

### 3.2 Checks performed

| Item | Method | Result |
|---|---|---|
| Source digests | `sha256sum` before/after the documentation pass | identical |
| `.move` / `Move.toml` / `Move.lock` untouched | `git status` | no change from the documentation pass |
| Secrets / credentials scan | manual review of both modules and `Move.toml` | none found |
| External dependencies limited to the Sui framework | `Move.toml` review | confirmed |
| **Build** | `sui move build` with `sui 1.85.2-e36218779b8c` | **exit 0** — no errors; 19 linter warnings (`WC02021` ×12, `WC09001` ×4, `WC09002` ×1, `WC04037` ×1 in the fixture, `WC09011` ×1), none fixed because the code is frozen |
| **Unit tests executed** | `sui move test` with `sui 1.85.2-e36218779b8c` | **35 passed, 0 failed** — `Test result: OK. Total tests: 35; passed: 35; failed: 0`, exit 0 |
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
| `tests/*.move` (2 files) | Move test modules | Supporting evidence, not audited |
| `*.md` (root, 5 files) + `docs/*.md` (4 files) | Markdown | Documentation |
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
- **No remediation is included in this delivery.** The code is delivered in its audited state so that
  findings map to a fixed, reproducible source. The client's own status register is
  `AUDIT_FINDINGS_INTERNAL.md`.
- **`AUDIT_FINDINGS_INTERNAL.md` is not part of the submission.** It exists so the client has a
  remediation backlog; sending it to the auditor would anchor the review.

---

## 5. Known open items before mainnet

1. **Uncommitted code.** The `agent_firewall` rewrite is a working-tree delta over `295839d`; commit it
   so the audit maps to a commit hash.
2. **Framework revision not pinned in the manifest.** `Move.toml` uses `rev = "framework/testnet"`, a
   branch. `Move.lock` pins `25e8dad3…d81b`, so lockfile-honouring builds are reproducible, but the
   next resolution is unconstrained.
3. **Package address is `0x0`.** The real address is assigned at `sui client publish`; no
   `Published.toml` exists.
4. **No upgrade policy chosen.** The `UpgradeCap` disposition (multisig + timelock, or burn) must be
   decided before publishing (`SPECIFICATION.md` §10).
5. **Legacy gate ignores the identity.** `check_and_update` does not consult `identity.revoked`; the
   firewall should move to `check_and_update_with_identity` (INT-001a).
6. **`record_action` is permissionless.** Reputation is self-reported; documented limitation, `AdminCap`
   parameter planned for Q1 2027 (INT-016).
7. **A proof is not a Circle-verified signature.** Only the same-PTB atomic gate restricts payment
   (INT-017).
8. **Window semantics.** The daily window restarts on first use after expiry, so two full budgets can
   be spent minutes apart across a boundary (INT-006); timestamp additions are unchecked (INT-012).
9. **Ten untested branches.** `docs/COVERAGE_MATRIX.md` §7 lists G1–G10 with suggested tests.
10. **Licence mismatch.** `LICENSE` is MIT; `Move.toml` declares BSL-1.1.

---

## 6. Documentation pass record (2026-12-04)

Rewrote the documentation for the final code state. No `.move` file, `Move.toml`, `Move.lock`, test
file or TypeScript/Node code was modified.

| Document | Change |
|---|---|
| `SPECIFICATION.md` | Rewritten (rev. 3.3 → 4.0) for `agent_firewall`: package rename, `check_and_update` / `check_and_update_with_identity` replacing `evaluate_transfer`, the `ApprovalProof` system, pause/unpause, `bind_identity`, `remove_recipient`, shared objects, sponsored transactions, Circle USDC settlement, PTB atomic gate, 12 invariants, 7 non-invariants, 19 abort codes, known limitations |
| `BUSINESS_LOGIC.md` | Rewritten (rev. 1.2 → 2.0): shared identities, two settlement paths, pause/revoke levels, sponsored gas, Circle decimals, HITL honesty (the incidental owner-signature approval is gone), permissionless `record_action` |
| `docs/TEST_REPORT.md` | Rewritten: Sui 1.85.2 run, 35 tests, 19 warnings classified, test-harness fix recorded, gaps |
| `docs/COVERAGE_MATRIX.md` | Rewritten: 50 cases across policy/identity/proof, gaps G1–G10, non-applicable classes, event coverage |
| `docs/DELIVERY_INDEX.md` | Rewritten: `agent_firewall`, digests, 35 tests, reproduction commands |
| `AUDIT_FINDINGS_INTERNAL.md` | Rewritten (rev. 1.1 → 2.0): status of the 15 original findings against the new code, plus INT-016/017/018 raised by the rewrite |
| `README.md` | Updated: scope table, digests, 35 tests, two settlement paths, known limitations |
| `docs/LAYER7_ANCHORING.md` | Updated: `AgentIdentity` / `SpendApproved` / proof events, atomic gate vs proof trust boundary |
| `DELIVERY_CHECKLIST.md` | This revision (1.4 → 4.0) |

---

## 7. Sign-off

| Role | Name | Date | Reference |
|---|---|---|---|
| Client / delivery | Luis Guillermo Sanchez Jaramillo (Truslay) | 2026-12-04 | Contract No. 23112026/01 |
| Auditor | hProof OÜ — Dmytro Matviiv | — | — |

**Terms recap:** $1,020 USD, 100% prepaid (Clause 1.3); 2 business days of audit, 10 days for
remediation, 16 hours for the remediation check.

---

*Document version 4.0 — rewritten for the final `agent_firewall` package (35 tests, `sui 1.85.2`).
Revision 1.4 described `truslay_contracts` at `2309caf` with 23 tests.*
