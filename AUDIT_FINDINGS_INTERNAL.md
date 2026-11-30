# Internal Audit Findings — Truslay Move Contracts

**Status:** INTERNAL — not part of the HackenProof submission package.
**Purpose:** record every logic bug, security risk and code smell found during documentation QA, so the team has a remediation backlog, **without** changing the audited code.
**Contract reference:** HackenProof Contract No. 23112026/01 — Clauses 2.3 (materials immutable during audit) and 3.4 (changing delivered code voids the report and triggers a re-audit fee).
**Frozen commit:** `2309cafb6bea3fcad04b123d72f774f95e216ad5` — both `.move` files are byte-identical to it, and unchanged since they were introduced in `b1b8496` (see `DELIVERY_CHECKLIST.md` §3).

> **Do not fix these in `sources/`.** Every item below remains present in the delivered code on purpose. HackenProof must be able to find them independently, and the report they issue must map to the code they received. Remediation starts only after their report is delivered.

**Severity scale**

| Level | Meaning |
|---|---|
| **HIGH** | Breaks a stated security guarantee, or blocks the documented product flow. Do not go to mainnet with this open. |
| **MEDIUM** | Weakens a guarantee under realistic conditions, or creates an operational trap. Fix before mainnet. |
| **LOW** | Correctness or clarity defect with limited security impact. Fix when convenient. |
| **INFO** | Observation, no exploit path. |

**Summary:** 15 items — 4 HIGH, 6 MEDIUM, 4 LOW, 1 INFO.

| ID | Title | Severity | Function |
|---|---|---|---|
| INT-001 | Revocation is never enforced on the policy path | HIGH | `evaluate_transfer` |
| INT-002 | Approval is not bound to the payment (no hot potato) | HIGH | `evaluate_transfer` |
| INT-003 | No on-chain emergency stop for a live policy | HIGH | `spending_policy` (absent functions) |
| INT-004 | The agent key cannot call the approval path; caller model contradicts the flow | HIGH | `evaluate_transfer` |
| INT-005 | Object ownership and `owner` field can diverge (`store` + `public_transfer`) | MEDIUM | `evaluate_transfer`, `add_recipient` |
| INT-006 | Two full budgets can be spent minutes apart at a window boundary | MEDIUM | `evaluate_transfer`, `reset_daily_if_needed` |
| INT-007 | Recipient identifiers are unnormalised, unbounded opaque bytes | MEDIUM | `add_recipient`, `evaluate_transfer` |
| INT-008 | Unbounded allowlist growth with no removal (gas griefing / permanent DoS) | MEDIUM | `add_recipient`, `contains_recipient` |
| INT-009 | `api_key_hash` is public, non-unique and unbound | MEDIUM | `register_agent` |
| INT-010 | `create_policy` validates nothing | MEDIUM | `create_policy` |
| INT-011 | `E_ARITHMETIC_OVERFLOW` is dead code | LOW | `evaluate_transfer` |
| INT-012 | Unchecked `last_reset_timestamp + MS_PER_DAY` addition | LOW | `reset_daily_if_needed` |
| INT-013 | Revocation is irreversible; no reactivation path | LOW | `revoke_agent` |
| INT-014 | Unused `_ctx` parameter; abort code `0` collides across modules | LOW | `evaluate_transfer` |
| INT-015 | `assert_active` and `verify_agent` have no caller in the package | INFO | `agent_identity` |

---

## INT-001: Revocation is never enforced on the policy path

**Archivo:** `spending_policy.move`
**Función:** `evaluate_transfer`
**Severidad:** HIGH

**Descripción:** `evaluate_transfer` takes `agent_id: ID` and compares it with `policy.agent_id`. It never imports `agent_identity`, never receives `&Agent`, and never reads the `active` flag. The guard that would enforce it — `agent_identity::assert_active` — exists and is correct, but has no caller anywhere in the package. `spending_policy` and `agent_identity` share only a copied 32-byte identifier, not state.

**Impacto:** The advertised kill switch does not exist. A principal who revokes a leaked or misbehaving agent sees `Agent.active` flip to `false` and `AgentRevoked` emitted — and the agent's spending path keeps obtaining approvals, because approval depends only on the ID matching. In an incident, on-chain evidence will show a "revoked" agent that continued to be authorised, which is worse than having no kill switch at all (it creates a false assurance that also undermines the incident report and any SOX/GDPR narrative).

**Recomendación:** Change the signature to `evaluate_transfer(agent: &Agent, policy: &mut SpendingPolicy, recipient: vector<u8>, amount_usdc: u64, clock: &Clock, ctx: &TxContext)`, assert `object::id(agent) == policy.agent_id` (`E_AGENT_MISMATCH`) and then `agent_identity::assert_active(agent)` (`E_AGENT_INACTIVE`). Add `use truslay_contracts::agent_identity;` — same package, no manifest change. The signature change is breaking for the SDK, so coordinate the release. Alternative if the signature must stay: add an authoritative on-chain registry read (dynamic field on a shared registry), but that is a larger change.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-002: Approval is not bound to the payment (no hot potato)

**Archivo:** `spending_policy.move`
**Función:** `evaluate_transfer`
**Severidad:** HIGH

**Descripción:** The function returns `()` and produces no object. Its only effects are `daily_spent_usdc += amount` and a `TransferApproved` event. Nothing on-chain consumes the approval, nothing prevents the caller from stopping there, and nothing prevents a payment from happening in a separate transaction that never called the policy at all. The `(recipient, amount)` pair is checked and then discarded.

**Impacto:** The policy is advisory, not enforcing. Any payment path that forgets, skips or bypasses `evaluate_transfer` moves funds with no limit at all — the limits only bind code that chooses to ask. The reverse also holds: an approval can charge the daily budget while the payment never happens (budget burned for nothing, no compensating path). For an auditor this reads as "the control can be trivially circumvented", which is the single most damaging finding class for a spending-control product.

**Recomendación:** Return a hot potato, e.g. `public struct TransferReceipt { policy_id: ID, recipient: vector<u8>, amount_usdc: u64, window_anchor: u64 }` with **no abilities**, and make the settlement function (the one that performs `coin::split`/`transfer`) take it by value and consume it. Without `drop`, the transaction cannot end holding a receipt, so approval and payment become one atomic step. Add an explicit `cancel(receipt)` (or an expiry checked against `Clock`) so a failed settlement can release the charge, and never give the receipt `store`, or it can be smuggled out of the transaction.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-003: No on-chain emergency stop for a live policy

**Archivo:** `spending_policy.move`
**Función:** none — `pause`, `unpause`, `update_limits`, `remove_recipient` do not exist
**Severity:** HIGH

**Descripción:** Limits are fixed at creation (`max_per_tx_usdc`, `daily_budget_usdc` have no setters) and `allowed_recipients` is append-only. There is no pause flag, no way to lower a ceiling, and no way to delete a payee. Combined with INT-001, an incident responder has **no on-chain action** that stops approvals on an existing policy.

**Impacto:** During an incident the only mitigations are off-chain (shut down the SDK, block the API) or transferring the policy object away from the operational address (INT-005). If the compromised path is the SDK or a service that already holds the object, neither is guaranteed. A wrong payee added by mistake can never be removed: the only fix is a brand-new policy, while the old one stays valid on-chain forever, and any code still holding it keeps approving.

**Recomendación:** Add `paused: bool` to `SpendingPolicy`; add `pause(policy, ctx)` / `unpause(policy, ctx)` gated on `sender == policy.owner`, and make `evaluate_transfer` abort with a new `E_POLICY_PAUSED` when paused. Add `update_limits(policy, max_per_tx, daily_budget, ctx)` with the invariant `max_per_tx <= daily_budget` and `daily_spent <= daily_budget` re-checked, plus `remove_recipient(policy, recipient, ctx)` (swap-remove or rebuild) keeping the dedup guarantee. Emit `PolicyPaused`, `PolicyUnpaused`, `LimitsUpdated`, `RecipientRemoved` events.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-004: The agent key cannot call the approval path; caller model contradicts the flow

**Archivo:** `spending_policy.move`
**Función:** `evaluate_transfer`
**Severidad:** HIGH

**Descripción:** `evaluate_transfer` takes `policy: &mut SpendingPolicy`. `SpendingPolicy` is an **owned** object, and on Sui a transaction that uses an owned object by mutable reference must be signed by that object's owner. The policy is created and transferred to the principal (`create_policy` → `transfer::public_transfer(policy, owner)`). Therefore only the principal's address can submit the approval transaction. The agent — whose only credential is the off-chain API key hashed into `Agent.api_key_hash` — has no on-chain identity and cannot sign for the policy object. Separately, `_ctx` is unused, so there is no sender check at all.

**Impacto:** The documented product flow (agent runtime asks the policy for approval per payment) is not executable as designed. Either the principal signs every payment — which removes the autonomy the product sells and makes "gasless agent payments" meaningless, since a signature is still needed per transfer — or the policy object must be handed to the agent's address, which then breaks the principal's own `add_recipient` (INT-005). In practice integrators will hit this on the first end-to-end test, so the risk is a launch blocker plus a likely re-design after the audit.

**Recomendación:** Decide the caller model explicitly and encode it:
- *Agent-signed model:* move the policy to a shared object (or a shared `PolicyAccount` wrapper via dynamic fields) and authenticate the caller in code — e.g. store `agent_address` in the policy and assert `tx_context::sender(ctx) == policy.agent_address`, replacing the useless `_ctx`.
- *Principal-signed model:* keep ownership, delete the pretence of autonomy, and document that the principal signs each approval (HITL by construction).
Either way, add an explicit `E_NOT_AGENT` check; relying on the object-ownership rule silently is what makes the flow unclear.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-005: Object ownership and `owner` field can diverge (`store` + `public_transfer`)

**Archivo:** `spending_policy.move`
**Función:** `evaluate_transfer`, `add_recipient`
**Severidad:** MEDIUM

**Descripción:** `SpendingPolicy has key, store`. Because of `store`, any programmable transaction block can call `0x2::transfer::public_transfer` on it, and any module can wrap it. Two different notions of ownership then apply: the **object owner** (Sui's input rule) decides who may call `evaluate_transfer`; the **`owner` field** decides who may call `add_recipient`. Nothing keeps them equal, no function updates `owner`, and there is no way for the principal to reclaim a policy once the object has moved.

**Impacto:** A policy sent to another address (deliberately, or by a compromised key, or by a wrapper contract holding it) can keep issuing approvals that charge the budget, while the principal retains — and cannot exercise — the right to add recipients. This is a persistent split-brain state with no recovery path, and it can be produced by third-party code that never calls this package.

**Recomendación:** Make the two notions one. Either drop `store` from `SpendingPolicy` (leaving `key` only, so transfers must go through module code) and add an explicit `transfer_ownership(policy, new_owner, ctx)` that updates both the object owner and the field; or keep `store` and authenticate on `policy.owner == tx_context::sender(ctx)` in `evaluate_transfer` instead of relying on object ownership.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-006: Two full budgets can be spent minutes apart at a window boundary

**Archivo:** `spending_policy.move`
**Función:** `evaluate_transfer`, `reset_daily_if_needed`
**Severidad:** MEDIUM

**Descripción:** The window is not rolling: `reset_daily_if_needed` zeroes `daily_spent_usdc` and sets `last_reset_timestamp = now` on the first evaluation at or after `last_reset + 24h`. Spend happens before the boundary and again immediately after it, and both are fully charged within the same 24-hour span of wall-clock time. Because the anchor is reset to `now` (not advanced by whole windows), the boundary also drifts with activity.

**Impacto:** A daily-budget control intended to cap loss per day can authorise up to twice the budget inside a couple of minutes: 500 USDC at 23:59:50 and another 500 at 00:00:10 of the policy window. Over a month, drift makes the "day" progressively longer, so the effective exposure exceeds the configured daily limit. For a limit control this is a real loss-of-guarantee, though it requires timing.

**Recomendación:** Make the window fixed rather than activity-anchored: advance the anchor by whole windows (`last_reset_timestamp += MS_PER_DAY * ((now - last_reset_timestamp) / MS_PER_DAY)`) and, on reset, charge the previous window's overshoot or cap the new window to the remaining fraction. For a strict guarantee, switch to `sui::table::Table<u64, u64>` keyed by `now / MS_PER_DAY` (per-day buckets), which gives an exact calendar window with O(1) updates.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-007: Recipient identifiers are unnormalised, unbounded opaque bytes

**Archivo:** `spending_policy.move`
**Función:** `add_recipient`, `evaluate_transfer`
**Severidad:** MEDIUM

**Descripción:** Allowlist entries are `vector<u8>` with no length limit (only `> 0`), no address validation, no canonical form, and no hashing. Matching is raw byte equality. The same logical payee can therefore be represented by several distinct entries (`0xAbC…` vs `abc…`, hex vs raw, checksummed vs not, with/without a rail prefix), and an arbitrary-length blob can be whitelisted as a "recipient". There is no accessor for the list, so off-chain consumers must rebuild it from events.

**Impacto:** Two failure modes. (a) *False trust*: the owner whitelists a payee in one encoding; the settlement layer derives a different encoding for the same payee, so legitimate payments are refused and operators "fix" it by adding a second entry — expanding the allowlist beyond intent. (b) *Bypass risk on the off-chain side*: because the contract only compares bytes, any off-chain component that maps an allowlisted string to an on-chain address owns the real security boundary; a canonicalisation bug there redirects funds with a valid on-chain approval. Unbounded entry length also lets a single entry inflate every future comparison cost (INT-008).

**Recomendación:** Fix the encoding on-chain: accept `address` (or a `vector<u8>` of exactly 20/32 bytes), reject everything else, and store a `vector<address>` or a `Table<address, bool>` for O(1) membership. If rail-specific identifiers are needed, store a `Blake2b256`/SHA-256 digest of the canonical string so encoding differences cannot fork an identity, and expose a read-only accessor (or emit `RecipientAdded` only, documented as the rebuild source).

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-008: Unbounded allowlist growth with no removal (gas griefing / permanent DoS)

**Archivo:** `spending_policy.move`
**Función:** `add_recipient`, `contains_recipient`
**Severidad:** MEDIUM

**Descripción:** `add_recipient` has no cap on `allowed_recipients`, and no function removes entries. `contains_recipient` performs a linear `while` scan on every evaluation, so `evaluate_transfer` cost is O(n·m) in list size and entry length, and populating a list of `n` entries costs O(n²) in total.

**Impacto:** A long-lived policy accumulates payees and its per-payment cost grows with them. Once the scan no longer fits in a transaction's gas budget, the policy is **permanently unusable**: payments cannot be approved and the list cannot be shrunk or abandoned in place — recovery requires a new policy, which also means a new allowlist and new events for every consumer. Growth is owner-driven, so this is self-inflicted or reached through ordinary long use rather than by a stranger, but it is unrecoverable.

**Recomendación:** Replace the vector with `sui::table::Table<vector<u8>, bool>` (or `Table<address, bool>`) for O(1) lookup and O(1) removal, keep a separate bounded `vector` only if iteration is needed for indexing, and cap the list explicitly (e.g. `MAX_RECIPIENTS` with a new `E_TOO_MANY_RECIPIENTS`). Add `remove_recipient` (INT-003) so the list can be pruned.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-009: `api_key_hash` is public, non-unique and unbound

**Archivo:** `agent_identity.move`
**Función:** `register_agent`
**Severidad:** MEDIUM

**Descripción:** `register_agent` accepts any non-empty byte string as `api_key_hash`, enforces no uniqueness, and republishes it in `AgentRegistered`. The hash function is unspecified. Two agents can therefore carry the same fingerprint, and every fingerprint is permanently readable from cheap event history.

**Impacto:** (a) If the API key has low entropy (short, structured, or human-chosen), the published hash permits an offline dictionary attack, and the hash function is not even pinned in the contract, so integrators may pick a weak one. (b) Duplicate fingerprints destroy the mapping "one credential ↔ one agent": revoking one agent leaves a second, still-active agent claiming the same credential, so the identity layer cannot answer "is this key still valid?". (c) A hash is not a commitment to an address, so nothing binds the credential to the wallet that will sign payments.

**Recomendación:** Store a `Blake2b256` digest of a high-entropy, server-generated key (document the exact preimage format), add a uniqueness registry (shared `Table<vector<u8>, ID>` or a `Table` on a shared registry object) that aborts with `E_DUPLICATE_KEY_HASH`, and consider hashing with a per-agent salt stored off-chain so the digest is not a global lookup key. Alternatively bind the agent to its signing address explicitly (`agent_address: address`) and drop the hash from the event payload.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-010: `create_policy` validates nothing

**Archivo:** `spending_policy.move`
**Función:** `create_policy`
**Severidad:** MEDIUM

**Descripción:** The function accepts any `ID` (existence and liveness unchecked), `max_per_tx_usdc == 0`, `daily_budget_usdc == 0`, and `daily_budget_usdc < max_per_tx_usdc`. It also accepts an `agent_id` that was never issued — the tests demonstrate `object::id_from_address(@0xDEAD)`. No `has`-style validation and no cross-module check exist.

**Impacto:** Policies that are silently inert (`max_per_tx = 0` refuses every payment) or effectively capped by a smaller budget than advertised are indistinguishable on-chain from correct ones, and `PolicyCreated` will index them as live. A typo in `agent_id` produces a policy that can never authorise the intended agent but can still be used with any caller that supplies the same wrong ID. The operator sees "policy created, limits $50/$500" while the real behaviour is different, which is exactly the class of misconfiguration that later looks like a security incident.

**Recomendación:** Assert `max_per_tx_usdc > 0` (`E_INVALID_AMOUNT` or a new `E_INVALID_LIMITS`), `daily_budget_usdc >= max_per_tx_usdc`, and — once `evaluate_transfer` takes `&Agent` (INT-001) — take `agent: &Agent` in `create_policy` too and derive `agent_id` from `object::id(agent)`, which makes a phantom ID impossible.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-011: `E_ARITHMETIC_OVERFLOW` is dead code

**Archivo:** `spending_policy.move`
**Función:** `evaluate_transfer`
**Severidad:** LOW

**Descripción:** `let new_spent = policy.daily_spent_usdc + amount_usdc;` aborts with the VM arithmetic error on overflow, so the following `assert!(new_spent >= policy.daily_spent_usdc, E_ARITHMETIC_OVERFLOW)` can never fail. Code `7` is unreachable.

**Impacto:** No security impact (the overflow is still prevented). But an integrator mapping abort codes to user messages will build an unreachable branch, and the presence of the guard suggests an overflow check exists at the application level when it does not. The test suite asserts the VM error, not code `7`, which is easy to misread as coverage of this guard.

**Recomendación:** Either delete the assertion, or make it meaningful — e.g. use `std::u64::checked_add` where available (or compare `amount_usdc > daily_budget - daily_spent` before adding) and keep `E_ARITHMETIC_OVERFLOW` for the checked path. Update the test to assert the surviving behaviour.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-012: Unchecked `last_reset_timestamp + MS_PER_DAY` addition

**Archivo:** `spending_policy.move`
**Función:** `reset_daily_if_needed`
**Severidad:** LOW

**Descripción:** `now_ms >= policy.last_reset_timestamp + MS_PER_DAY` adds two `u64` values without a checked operation. `last_reset_timestamp` comes from the `Clock` (currently ~1.7·10¹² ms), so overflow requires a timestamp near 1.8·10¹⁹ ms — hundreds of millions of years away.

**Impacto:** Unreachable in practice; if it ever did overflow, the whole evaluation would abort with the VM arithmetic error and the policy would be unusable rather than exploitable. Recorded for completeness, since the package has an explicit (dead) overflow guard elsewhere and this addition has none.

**Recomendación:** Use `last_reset_timestamp.checked_add(MS_PER_DAY)` semantics or compare `now_ms - policy.last_reset_timestamp >= MS_PER_DAY` (safe while `now >= last_reset`, which INV-5 guarantees).

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-013: Revocation is irreversible; no reactivation path

**Archivo:** `agent_identity.move`
**Función:** `revoke_agent`
**Severidad:** LOW

**Descripción:** `revoke_agent` sets `active = false` and no code path sets it back. There is no `reactivate_agent`, no expiry, and no way to rotate `api_key_hash` on an existing identity.

**Impacto:** Operational, not exploitable. A mistaken revocation (or a false-positive leak alarm) permanently retires the identity: the principal must register a new agent and a new policy, and every external reference to the old `agent_id` — dashboards, audit exports, the SDK's stored ID, historical `TransferApproved` events — keeps pointing at a dead identity. Key rotation is equally impossible, so rotating a credential always means a new agent and a new allowlist.

**Recomendación:** Add `reactivate_agent(agent, ctx)` gated on `sender == agent.owner` plus a cooldown or a two-step timelock if "revocation must be hard to undo" is a requirement, and `rotate_api_key(agent, new_hash, ctx)` emitting `ApiKeyRotated`. Document the intended semantics of revocation in the spec so the auditor can judge whether irreversibility is deliberate.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-014: Unused `_ctx` parameter; abort code `0` collides across modules

**Archivo:** `spending_policy.move`
**Función:** `evaluate_transfer`
**Severidad:** LOW

**Descripción:** `_ctx: &TxContext` is accepted and never used, which is the visible symptom of the missing sender check (INT-004). Separately, `E_UNAUTHORIZED = 0` is declared in both modules for different rules, so an abort code of `0` is only meaningful when combined with the failing package/module address.

**Impacto:** The unused parameter invites the reading "sender was considered and deliberately not checked", which is the opposite of a documented decision. The shared code `0` makes off-chain error mapping ambiguous if a client identifies aborts by code alone, which is a common shortcut in SDKs.

**Recomendación:** Either use `ctx` for an explicit authorization assertion (preferred, INT-004) or remove the parameter from the signature so the absence of a sender check is explicit. Give each module a distinct abort-code range (e.g. `agent_identity` 0–99, `spending_policy` 100–199) and document it in `SPECIFICATION.md` §1.2/§2.2.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## INT-015: `assert_active` and `verify_agent` have no caller in the package

**Archivo:** `agent_identity.move`
**Función:** `assert_active`, `verify_agent`
**Severidad:** INFO

**Descripción:** Both functions are `public` and correct, but nothing in `truslay_contracts` calls them; they exist for an external consumer that currently does not exist. A compiler build may surface them as unused public API in warnings, not errors.

**Impacto:** No direct impact, but it is the clearest on-chain evidence that the revocation guard was designed and then not wired in (INT-001). An auditor may reasonably ask whether the SDK calls these functions off-chain, which would be a client-side-only control.

**Recomendación:** Wire `assert_active` into `evaluate_transfer` (INT-001) so the guard is enforced where it matters. Keep `verify_agent` as the boolean form for external modules.

**Estado:** PENDIENTE (no arreglar hasta recibir reporte de HackenProof)

---

## Recommended remediation order (after the HackenProof report)

1. **Decide the caller model** (INT-004) — every other design fix depends on who signs the approval.
2. **Enforce revocation** (INT-001 + INT-015) — smallest change with the largest guarantee restored.
3. **Bind approval to payment** (INT-002) — hot potato + settlement function; breaking change, coordinate with the SDK.
4. **Add the incident-response surface** (INT-003) — `paused`, `pause`/`unpause`, `update_limits`, `remove_recipient`.
5. **Fix the window** (INT-006 + INT-012) — exact rolling/day-bucket semantics.
6. **Canonicalise recipients and cap the list** (INT-007 + INT-008) — `Table<address, bool>`.
7. **Harden identity** (INT-009 + INT-010 + INT-013) — unique hashes, validation, rotation.
8. **Clean up** (INT-005, INT-011, INT-014) — abilities, dead code, abort ranges.

Each step needs its own test additions and a new audit round if it changes the security model; per Contract Clause 3.4, none of it may be applied to the delivered commit.

---

*Internal document, version 1.1 — baseline reference unified to the frozen commit `2309cafb6bea3fcad04b123d72f774f95e216ad5` (1.0 dated 2026-11-28). Companion to `SPECIFICATION.md` §4 (invariants), §5 (access control), §6 (capabilities), §7 (gas), §8 (upgradeability) and §12 (open items).*
