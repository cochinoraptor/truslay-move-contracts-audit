# Delivery Checklist — HackenProof Audit

**Engagement:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo — Truslay (Colombia)
**Auditor:** hProof OÜ (Estonia), rep. Dmytro Matviiv
**Repository:** `github.com/cochinoraptor/truslay-move-contracts-audit`
**Baseline code commit:** `b1b8496` — *Initial commit: Truslay Move contracts for audit*
**Package:** `truslay_contracts` — Sui Move 2024

---

## 1. Deliverable checklist

- [x] **Complete source code** — `sources/spending_policy.move` (211 lines) and `sources/agent_identity.move` (105 lines)
- [x] **`Move.toml` with dependencies** — `Sui` framework dependency, `edition = "2024.beta"`, package address `0x0`
- [x] **`SPECIFICATION.md` complete** — H2 per contract and H3 per function; purpose, constants with values, structs with abilities, events with fields, every public/entry function with parameters, returns, pre- and post-conditions and abort codes; inter-contract interaction (flow diagram, calls, shared data); worked PTB example; dependencies; Move/compiler version
- [x] **Unit tests included** — `tests/spending_policy_tests.move` (12 tests) and `tests/agent_identity_tests.move` (6 tests), 18 in total, written against `sui::test_scenario` + `#[test_only]` clock helpers; *execution pending, see §3*
- [x] **`BUSINESS_LOGIC.md` in plain language** — user flow, business rules, three worked examples, SDK integration described without implementation detail
- [x] **No secrets or hardcoded credentials** — no keys, tokens, mnemonics, endpoints or private RPC URLs anywhere in the tree. The only credential-shaped field is `Agent.api_key_hash`, which stores a hash by design; the raw key never goes on-chain
- [x] **No undocumented external dependencies** — only the Sui framework and the Move standard library (`std::vector`, `sui::clock`, `sui::event`, `sui::object`, `sui::transfer`, `sui::tx_context`). No oracles, no off-chain services, no third-party packages
- [x] **Clean repository** — no uncommitted changes at hand-off (`git status` clean, `main` in sync with `origin/main`)

---

## 2. File inventory

| Path | Purpose | Status |
|---|---|---|
| `Move.toml` | Package manifest, framework dependency, edition | present (unchanged) |
| `sources/agent_identity.move` | Agent identity, activation flag, revocation | present (unchanged) |
| `sources/spending_policy.move` | Per-tx / daily limits, whitelist, transfer evaluation | present (unchanged) |
| `tests/agent_identity_tests.move` | Identity unit tests | added |
| `tests/spending_policy_tests.move` | Policy unit tests | added |
| `SPECIFICATION.md` | Technical specification for the auditor | added |
| `BUSINESS_LOGIC.md` | Plain-language behaviour for non-technical readers | added |
| `DELIVERY_CHECKLIST.md` | This document | added |

> **Layout note.** The task brief listed the two `.move` files at the repository root. They live in `sources/`, which is the layout the Sui package manager requires: `sui move build` and `sui move test` only compile modules from `sources/` and `tests/`. Moving them to the root would make the package unbuildable, so the Sui layout was kept. Paths in this document are authoritative.

---

## 3. Verification status

| Item | Method | Result |
|---|---|---|
| Working tree clean before commit | `git status` | clean |
| Source files present, line counts | `wc -l` | 105 + 211 lines |
| Secrets / credentials scan | manual review of both modules and `Move.toml` | none found |
| External dependencies limited to Sui framework | `Move.toml` review | confirmed |
| **Unit tests executed** | `sui move test` | **not run** — the Sui CLI is not installed in the delivery environment (`sui: command not found`) |
| Build / bytecode | `sui move build` | **not run** — same reason |

**What this means for the auditor:** every `.move` file was reviewed by hand, but no compiler ever saw them. Test and build execution is the first thing to run:

```bash
sui --version
sui move build
sui move test
```

If a test fails to compile, the failure will point at the Sui framework API version in use (`test_scenario`, `clock::create_for_testing`, `clock::set_for_testing`, `clock::destroy_for_testing`, `#[expected_failure(arithmetic_error)]`), not at the contracts, which are delivered exactly as audited. Please report any such failure to the client so the test files can be corrected; the audit scope is the two source modules.

---

## 4. Scope boundary

- **In scope:** `sources/spending_policy.move`, `sources/agent_identity.move`, and the package manifest.
- **Out of scope:** the Truslay SDK, the off-chain firewall service, the console, the deployment pipeline (Dokploy), and the deployed bytecode — the package is unpublished (`truslay_contracts = "0x0"`), so no on-chain object exists yet.
- **No remediation is included in this delivery.** The contracts are delivered in their audited state so that findings map to a fixed, reproducible commit. Items the client has already identified internally are recorded in `SPECIFICATION.md` §7 so the auditor can confirm or reject them rather than rediscover them.

---

## 5. Known open items before mainnet

These do not block the audit; they are listed so the auditor knows they are already known.

1. **Framework revision not pinned.** `Move.toml` uses `rev = "framework/mainnet"`, a branch. Pin it to a commit hash before mainnet so builds are reproducible.
2. **Package address is `0x0`.** The real address is assigned at `sui client publish`; no `Published.toml` exists yet.
3. **No upgrade policy has been chosen.** Sui requires the upgrade policy and the upgrade `UpgradeCap` disposition to be decided (and ideally a timelock) before publishing.
4. **Revocation is not a kill switch on the policy path.** `evaluate_transfer` does not receive the `Agent` and never reads `active`; there is no `pause`/`unpause`, no `update_limits` and no `remove_recipient`. Incident response today = registering a new agent and a new policy.
5. **Approval is not bound to payment.** `evaluate_transfer` returns nothing, so nothing cryptographically ties the approved amount and recipient to the transfer that follows.
6. **Dead overflow guard.** `E_ARITHMETIC_OVERFLOW (7)` is unreachable; the `+` aborts first with the VM arithmetic error. The `arithmetic_overflow_aborts` test asserts the VM error, not the custom code.

---

## 6. Sign-off

| Role | Name | Date | Reference |
|---|---|---|---|
| Client / delivery | Luis Guillermo Sanchez Jaramillo (Truslay) | 2026-11-28 | Contract No. 23112026/01 |
| Auditor | hProof OÜ — Dmytro Matviiv | — | — |

**Terms recap:** $1,020 USD, 100% prepaid (Clause 1.3); 2 business days of audit, 10 days for remediation, 16 hours for the remediation check.

---

*Document version 1.0.*
