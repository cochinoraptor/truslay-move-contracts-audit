# Delivery Checklist — HackenProof Audit

**Engagement:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo — Truslay (Colombia)
**Auditor:** hProof OÜ (Estonia), rep. Dmytro Matviiv
**Repository:** `github.com/cochinoraptor/truslay-move-contracts-audit`
**Baseline code commit:** `b1b8496` — *Initial commit: Truslay Move contracts for audit*
**Package:** `truslay_contracts` — Sui Move 2024
**Documentation revision:** 3.1 (QA pass of 2026-11-28 plus strict scope isolation; see §3.3 and §6)

---

## 1. Deliverable checklist

- [x] **Complete source code** — `sources/spending_policy.move` (211 lines) and `sources/agent_identity.move` (105 lines), **byte-identical to `b1b8496`** (SHA-256 recorded in §3)
- [x] **`Move.toml` with dependencies** — `Sui` framework dependency, `edition = "2024.beta"`, package address `0x0`; unchanged, no missing dependency found (§6, Phase 4)
- [x] **`SPECIFICATION.md` complete** — H2 per contract and H3 per function (including the two private helpers); purpose, constants with values, structs with abilities, events with fields, every public/entry function with parameters, returns, pre- and post-conditions and abort codes; inter-contract interaction (flow diagram, calls, shared data); **state invariants** (what holds / what does not); **access-control matrix**; **capability and hot-potato model**; **gas and complexity limits**; **upgradeability and mutability**; dependency table; Move/compiler version; worked PTB example; open items; verification record
- [x] **Unit tests included** — `tests/spending_policy_tests.move` (12 tests) and `tests/agent_identity_tests.move` (6 tests), 18 in total, written against `sui::test_scenario` + `#[test_only]` clock helpers; *execution pending, see §4*
- [x] **`BUSINESS_LOGIC.md` in plain language** — user flow, business rules, three worked examples, SDK integration, platform context (zkLogin identity, gas sponsorship, USDC with six decimals, human-in-the-loop) and an explicit list of what this version does not do
- [x] **No secrets or hardcoded credentials** — no keys, tokens, mnemonics, endpoints or private RPC URLs anywhere in the tree. The only credential-shaped field is `Agent.api_key_hash`, which stores a hash by design; the raw key never goes on-chain
- [x] **No undocumented external dependencies** — only the Sui framework and the Move standard library (`std::vector`, `sui::clock`, `sui::event`, `sui::object`, `sui::transfer`, `sui::tx_context`). No oracles, no off-chain services, no third-party packages
- [x] **Clean repository** — no uncommitted changes at hand-off (`git status` clean, `main` in sync with `origin/main`)
- [x] **Repository scope isolation (Move only)** — `git ls-files` returns exactly 9 paths: 2 Move modules, 2 Move test modules, `Move.toml` and 4 Markdown documents. No TypeScript, JavaScript, TSX/JSX, JSON manifest, lockfile, YAML, HTML, CSS, `node_modules/`, `src/`, `public/` or build output anywhere in the tree (§3.3)
- [ ] **Internal findings register** — `AUDIT_FINDINGS_INTERNAL.md` exists for the client's remediation backlog. **Not part of the auditor submission** (§4); excluded so the review stays independent

---

## 2. File inventory

| Path | Purpose | Status |
|---|---|---|
| `Move.toml` | Package manifest, framework dependency, edition | present (unchanged) |
| `sources/agent_identity.move` | Agent identity, activation flag, revocation | present (unchanged since `b1b8496`) |
| `sources/spending_policy.move` | Per-tx / daily limits, whitelist, transfer evaluation | present (unchanged since `b1b8496`) |
| `tests/agent_identity_tests.move` | Identity unit tests (6) | added |
| `tests/spending_policy_tests.move` | Policy unit tests (12) | added |
| `SPECIFICATION.md` | Technical specification for the auditor | added, rev. 3.0 |
| `BUSINESS_LOGIC.md` | Plain-language behaviour for non-technical readers | added, rev. 1.1 |
| `DELIVERY_CHECKLIST.md` | This document | added, rev. 1.1 |
| `AUDIT_FINDINGS_INTERNAL.md` | Internal bug/risk register (15 items), **not submitted** | added, rev. 1.0 |

> **Layout note.** The task brief listed the two `.move` files at the repository root. They live in `sources/`, which is the layout the Sui package manager requires: `sui move build` and `sui move test` only compile modules from `sources/` and `tests/`. Moving them to the root would make the package unbuildable, so the Sui layout was kept. Paths in this document are authoritative.

---

## 3. Verification status

### 3.1 Code immutability (Contract Clause 2.3)

The two audited modules must not change after delivery. Their hashes were recorded before the documentation QA pass and re-checked after it:

| File | SHA-256 |
|---|---|
| `sources/agent_identity.move` | `715bddd7e7a6a5c134274d3f7edf889027536a817261d85973d077947d8b4f6c` |
| `sources/spending_policy.move` | `baa92994e12aacd017de78e8cdfa95052e6090b7f1679efc613a1943c9375d30` |

Reproduce with `sha256sum sources/*.move`. Neither file was edited during the QA pass; no comments were added either, so the bytes match `b1b8496` exactly.

### 3.2 Checks performed

| Item | Method | Result |
|---|---|---|
| Working tree clean before commit | `git status` | clean |
| Source files present, line counts | `wc -l` | 105 + 211 lines |
| `.move` files unchanged | `sha256sum` before/after QA | identical (§3.1) |
| Secrets / credentials scan | manual review of both modules and `Move.toml` | none found |
| External dependencies limited to Sui framework | `Move.toml` review | confirmed |
| Documentation ↔ code alignment | element-by-element comparison, 18 functions / 7 types / 12 constants / 10 assert sites | 100% match after fixing one gap (private helpers had no subsection) — §6, Phase 1 |
| Abort codes in docs vs. `assert!` sites | manual comparison | match, including the unreachable `E_ARITHMETIC_OVERFLOW = 7` |
| **Unit tests executed** | `sui move test` | **not run** — the Sui CLI is not installed in the delivery environment (`sui: command not found`) |
| Build / bytecode | `sui move build` | **not run** — same reason |

**What this means for the auditor:** every `.move` file was reviewed by hand, but no compiler ever saw them. Test and build execution is the first thing to run:

```bash
sui --version
sui move build
sui move test
```

If a test fails to compile, the failure will point at the Sui framework API version in use (`test_scenario`, `clock::create_for_testing`, `clock::set_for_testing`, `clock::destroy_for_testing`, `#[expected_failure(arithmetic_error)]`), not at the contracts, which are delivered exactly as audited. Please report any such failure to the client so the test files can be corrected; the audit scope is the two source modules.

### 3.3 Repository content audit (scope isolation)

Every path in the repository, checked against the delivery scope. The sanity check is one question: *is there any file here that is not `.move`, `.toml`, `.md`, or a Move test?*

| Path | Type | Scope |
|---|---|---|
| `sources/spending_policy.move` | Move module | **In scope** |
| `sources/agent_identity.move` | Move module | **In scope** |
| `Move.toml` | Move manifest | In scope (build configuration) |
| `tests/spending_policy_tests.move` | Move test module | Supporting evidence, not audited |
| `tests/agent_identity_tests.move` | Move test module | Supporting evidence, not audited |
| `SPECIFICATION.md` | Markdown | Documentation |
| `BUSINESS_LOGIC.md` | Markdown | Documentation (includes the scope statement, §0) |
| `DELIVERY_CHECKLIST.md` | Markdown | Documentation |
| `AUDIT_FINDINGS_INTERNAL.md` | Markdown | Documentation — internal, exclude from the hand-off bundle (§4) |

**Answer to the sanity check: no.** There is no file outside those categories, and no directory other than `sources/` and `tests/`. Nothing was deleted in this pass because nothing extraneous was ever present: the repository has been Move-only since `b1b8496`, and the rest of the Truslay platform (local SDK, console, infrastructure) lives in separate repositories that this tree does not reference by path.

---

## 4. Scope boundary

- **In scope:** `sources/spending_policy.move`, `sources/agent_identity.move`, and the package manifest.
- **Out of scope:** the Truslay SDK, the off-chain firewall service, the console, the deployment pipeline (Dokploy), and the deployed bytecode — the package is unpublished (`truslay_contracts = "0x0"`), so no on-chain object exists yet.
- **No remediation is included in this delivery.** The contracts are delivered in their audited state so that findings map to a fixed, reproducible commit. Items the client has already identified internally are recorded in `SPECIFICATION.md` §12 and `AUDIT_FINDINGS_INTERNAL.md` so the auditor can confirm or reject them rather than rediscover them.
- **`AUDIT_FINDINGS_INTERNAL.md` is not part of the submission.** It exists so the client has a remediation backlog and a severity triage of its own. Sending it to the auditor would anchor the review and reduce the independence of the report; keep it in the repository but out of the hand-off bundle unless HackenProof asks for pre-existing findings.

---

## 5. Known open items before mainnet

These do not block the audit; they are listed so the auditor knows they are already known. Detail and recommendations: `AUDIT_FINDINGS_INTERNAL.md`.

1. **Framework revision not pinned.** `Move.toml` uses `rev = "framework/mainnet"`, a branch. Pin it to a commit hash before mainnet so builds are reproducible.
2. **Package address is `0x0`.** The real address is assigned at `sui client publish`; no `Published.toml` exists yet.
3. **No upgrade policy has been chosen.** Sui requires the upgrade policy and the `UpgradeCap` disposition to be decided (and ideally a timelock or multisig) before publishing; nothing in the package constrains it (`SPECIFICATION.md` §8).
4. **Revocation is not a kill switch.** `evaluate_transfer` does not receive the `Agent` and never reads `active` (INT-001).
5. **Approval is not bound to payment.** `evaluate_transfer` returns nothing, so nothing ties the approved amount and recipient to the transfer that follows (INT-002).
6. **No incident-response surface.** No `pause`/`unpause`, no `update_limits`, no `remove_recipient`; limits are fixed at creation and payees can only be appended (INT-003).
7. **Caller model is implicit.** Because the policy is an owned object, the principal's wallet must sign every approval; the agent's key cannot submit one, and the `_ctx` sender check is absent (INT-004, INT-005).
8. **Window semantics.** The daily window restarts on first use after 24 h, so two full budgets can be spent minutes apart across a boundary (INT-006).
9. **Dead overflow guard.** `E_ARITHMETIC_OVERFLOW (7)` is unreachable; the `+` aborts first with the VM arithmetic error. The `arithmetic_overflow_aborts` test asserts the VM error, not the custom code (INT-011).

---

## 6. QA pass record (2026-11-28)

Four phases, executed against the repository as delivered. No `.move` file was modified in any phase.

| Phase | What was done | Result |
|---|---|---|
| **1 — Code ↔ docs alignment** | Every `public`/`public entry` function, struct, event, constant and `assert!` site compared with `SPECIFICATION.md`; abort codes and their order of evaluation checked one by one | **Fully aligned.** 7 public functions in `agent_identity`, 9 in `spending_policy`, 2 private helpers, 2 structs, 5 events, 12 constants, 10 assert sites. One documentation gap found: `reset_daily_if_needed` and `contains_recipient` were described only in passing. **Fixed in the docs** (new §2.8), not in the code |
| **2 — Missing audit sections** | Checked for the artefacts auditors expect | Five were missing and have been **added to `SPECIFICATION.md`**: §4 state invariants (9 that hold, 8 that are falsified by the code), §5 access-control matrix (both authorization layers), §6 capability / hot-potato model, §7 gas and complexity limits, §8 upgradeability and mutability. Cross-references renumbered accordingly |
| **3 — Truslay business architecture** | Reviewed `BUSINESS_LOGIC.md` against the platform story (zkLogin, sponsored gas, USDC, HITL) | **Four integration topics were absent.** Added §6 with one subsection each, and §7 listing what this version does not do. Corrected Step 6 and Example 2, which implied revocation stops payments |
| **4 — Internal findings & config** | Logged every bug, risk and smell; reviewed `Move.toml` | **15 items recorded** in `AUDIT_FINDINGS_INTERNAL.md` (4 HIGH, 6 MEDIUM, 4 LOW, 1 INFO), none fixed in code. `Move.toml`: no critical dependency missing — only the Sui framework is used, so **no configuration change was made** |

**Documentation changes in this pass:** `SPECIFICATION.md` rewritten to rev. 3.0 (new §4–§8, helpers subsection, verification record, corrected dependency table deduplicating `sui::transfer`); `BUSINESS_LOGIC.md` to rev. 1.1 (platform integration, limits section, revocation honesty fix); `AUDIT_FINDINGS_INTERNAL.md` created; this checklist updated.

**Still unverified:** the package has never been compiled or tested (§3.2), so all alignment claims are against the source text, not against compiled bytecode.

---

## 7. Sign-off

| Role | Name | Date | Reference |
|---|---|---|---|
| Client / delivery | Luis Guillermo Sanchez Jaramillo (Truslay) | 2026-11-28 | Contract No. 23112026/01 |
| Auditor | hProof OÜ — Dmytro Matviiv | — | — |

**Terms recap:** $1,020 USD, 100% prepaid (Clause 1.3); 2 business days of audit, 10 days for remediation, 16 hours for the remediation check.

---

*Document version 1.2 — adds the repository content audit (§3.3) and the scope-isolation check (§1).*
