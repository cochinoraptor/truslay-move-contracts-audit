# Technical Specification — Truslay Agent Firewall

**Package:** `agent_firewall`
**Language:** Sui Move (Move 2024, `edition = "2024.beta"`)
**Modules:** `sources/agent_identity.move` (354 lines) and `sources/spending_policy.move` (808 lines)
**Contract reference:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo (Truslay, Colombia)
**Auditor:** hProof OÜ (Estonia), rep. Dmytro Matviiv
**Verified state:** branch `pre-mainnet/hackenproof-notes`, built from tag `v1.0.0-audited` (`b51150c`). **This branch is post-audit hardening and is not part of the audited tag**: it carries the HackenProof pre-mainnet notes 1–4 — the time-bucketed 24 h ledger, the allowlist re-check at consume, the `owner`-immutability rationale and the `AdminCap` custody runbook (`OPERATIONS.md`). Build exit 0 and 61/61 tests passing with `sui 1.85.2-e36218779b8c`. The frozen state that was audited is `main` at `3088b55`. This document supersedes revision 3.3, which described the previous `truslay_contracts` source (`evaluate_transfer`, owned objects, 23 tests).

---

## 0. System Overview

Truslay lets a principal (a person or a company) delegate spending to an autonomous AI agent without handing that agent an unbounded wallet. Two on-chain records carry the model:

- an **agent identity** (`AgentIdentity`) — *who is this agent, who governs it, and has the kill switch been tripped?*
- a **spending policy** (`SpendingPolicy<T>`) — *how much may this agent move per transaction and per 24 h, to which recipients, and is it currently frozen?*

Both are **shared objects**, not owned ones. That is the single most important structural decision in the package: on Sui only an object's owner may pass it as a transaction input, so an identity held by an admin could never be revoked by the admin while the agent is spending under it. Sharing the objects moves authorization out of object ownership and into explicit field checks against `ctx.sender()` (`owner`, `agent`). It also makes the package compatible with *sponsored transactions*: the agent's address signs the action, Truslay pays the gas (§7).

The two modules **do** call each other. `spending_policy` imports `agent_identity` and, on every identity-aware path, asserts that the policy's bound identity is the one supplied and that the identity is not revoked (§3). The identity kill switch is therefore enforced on-chain, not merely recorded (§4.2, INV-10).

**The package never moves USDC.** It moves *authorization*. Two settlement paths exist, both enforced on-chain, and they are not interchangeable (§2.1):

1. **`check_and_update` (atomic gate).** Called in the *same* PTB as the `Coin<USDC>` split and transfer. An abort reverts the payment with it, so the transaction digest is the proof that the spend was authorized.
2. **`generate_approval_proof` (in-PTB receipt).** Mints an `ApprovalProof` after every control passes. TRSLSCA-2: the proof has `key` without `store` or `drop`, so it is an atomic receipt. It cannot leave the PTB, and its only exit is `consume_approval_proof` inside the same PTB.

**Audit scope.** This document covers the two modules in `sources/` and nothing else. `sources/mock_usdc.move` is a test fixture (`MOCK_USDC` one-time witness + `mint`) and is out of scope. **`mock_usdc` is a test-only module.** Its `CoinMetadata` and `TreasuryCap` are frozen in `init` (the cap is locked, not burned, because `coin::destroy_treasury_cap` is not available in this framework revision), so no one can change the metadata or mint after deployment. Do not use this module in production. The Truslay SDK, the off-chain firewall service, the console and the deployment pipeline are out of scope; the boundary statement is in `BUSINESS_LOGIC.md` §0.

**Reading order:** §1 and §2 are per-module references; §3 covers the interaction; §4 invariants; §5 authorization; §6 capabilities; §7 shared objects and sponsored transactions; §8 the Circle/USDC settlement model; §9 gas; §10 upgradeability; §11 dependencies; §12 build and version; §13 worked example; §14 known limitations; §15 verification record.

---

## 1. `agent_identity.move`

### 1.1 Purpose

Answers one question: *is this agent still allowed to act, and who controls it?* An `AgentIdentity` records a sequential `agent_id`, the governing `owner`, the operational `agent` address that a spending policy binds to, a metadata URI, a reputation counter and a one-way `revoked` latch. The raw API key never touches the chain; the module stores no credential at all in this version (§14.3).

The module is minimal: no balances, no allowlist, no time-window logic. Its only terminal transition is `revoked: false → true`.

### 1.2 Constants

| Constant | Value | Purpose |
|---|---|---|
| `MAX_METADATA_LEN` | `512` | Upper bound on the metadata URI, so registration gas cannot be griefed by an unbounded string. |

### 1.3 Abort codes

| Code | Name | Raised when |
|---|---|---|
| `2` | `EAgentRevoked` | `assert_active` (and therefore `record_action`, `bind_identity` and every proof path) is called on a revoked identity. |
| `3` | `EMetadataTooLong` | Metadata URI is empty or longer than `MAX_METADATA_LEN`. |
| `4` | `EInvalidAgent` | `register_agent` received the zero address as the operational agent. |
| `5` | `ENotOwner` | `revoke_agent_as_owner` caller is not `identity.owner`. |
| `6` | `ERegistryOverflow` | `total_agents` would exceed `u64` (guard `registry.total_agents < 0xFFFF_FFFF_FFFF_FFFF`). |
| `7` | `ENotAuthorized` | `record_action` caller is neither `identity.owner` nor `identity.agent`. |

Codes are module-local: `2` here is `EAgentRevoked`, while `2` in `spending_policy` names a different error. Abort codes must always be read with the failing module. Code `1` is no longer used here: TRSLSCA-6 removed `ENotAdmin`, and the remaining codes keep their numbers.

### 1.4 Structures

#### `AdminCap`

```move
public struct AdminCap has key, store { id: UID }
```

Governance capability, minted **once** in `init` to the publisher. `key, store` only: it cannot be copied and cannot be dropped. It is a *separate type* from `spending_policy::AdminCap` — the two packages' admin paths are independent capabilities by design, and neither can substitute for the other (§6.1).

#### `AgentRegistry`

```move
public struct AgentRegistry has key {
    id: UID,
    total_agents: u64,
}
```

Shared in `init`. The global id counter (`agent_id` of a new identity is `total_agents + 1`). `total_agents` is monotone; ids are never reused.

#### `AgentIdentity`

```move
public struct AgentIdentity has key {
    id: UID,
    agent_id: u64,
    owner: address,
    agent: address,
    metadata_uri: String,
    reputation: u64,
    created_ms: u64,
    updated_ms: u64,
    revoked: bool,
}
```

| Field | Type | Meaning |
|---|---|---|
| `id` | `UID` | Sui object identity; read externally with `object::id`. |
| `agent_id` | `u64` | Sequential registry id, stable for the object's life. This is the value a policy stores when it is bound. |
| `owner` | `address` | Governing address: the `register_agent` sender. Required by `revoke_agent_as_owner`. |
| `agent` | `address` | Operational address allowed to spend under a policy. Set once; immutable, so a rotated key needs a new identity on purpose. |
| `metadata_uri` | `String` | Off-chain metadata pointer (name, capabilities, public-key location). 1–512 bytes. |
| `reputation` | `u64` | `+1` per `record_action`, decremented by the admin cap holder through `penalize`. Self-reported (§14.2). |
| `created_ms`, `updated_ms` | `u64` | Registration and last-metadata-update timestamps from the native `Clock`. |
| `revoked` | `bool` | One-way kill switch. There is no `unrevoke`. |

**Abilities:** `key` only. No `store`: the identity cannot be moved by third-party code with `public_transfer`, and no external module can wrap it. No `copy` (exactly one authoritative instance) and no `drop` (a revoked identity stays on-chain as an audit record). All fields are private; `register_agent` is the only constructor.

### 1.5 Events

| Event | Fields | Emitted by |
|---|---|---|
| `AgentRegistered` | `agent_id, owner, agent, metadata_uri, at_ms` | `register_agent` |
| `AgentMetadataUpdated` | `agent_id, metadata_uri, at_ms` | `update_metadata` |
| `AgentRevoked` | `agent_id, owner, agent, at_ms` | `revoke_agent`, `revoke_agent_as_owner` |
| `AgentAction` | `agent_id, kind, amount, recipient, at_ms` | `record_action` |
| `AgentPenalized` | `agent_id, amount, reputation_after, at_ms` | `penalize` |

All are `has copy, drop` and emitted with `sui::event::emit`.

### 1.6 `init`

```move
fun init(ctx: &mut TxContext)
```

Creates `AgentRegistry { total_agents: 0 }`, shares it, and transfers a fresh `AdminCap` to the publisher. Runs exactly once, at publish. The test runner does not execute `init`, which is why the module ships two `#[test_only]` constructors (§1.8).

### 1.7 Lifecycle functions

#### `register_agent`

```move
public fun register_agent(
    registry: &mut AgentRegistry,
    agent: address,
    metadata_uri: String,
    clock: &Clock,
    ctx: &mut TxContext,
): u64
```

Permissionless by design: creating an identity grants **no** spending rights, because a policy must be explicitly bound to it by an admin (`spending_policy::bind_identity`). `owner` is the sender.

Pre-conditions: `agent != @0x0` (`EInvalidAgent`), `0 < len(metadata_uri) <= 512` (`EMetadataTooLong`), counter below `u64` max (`ERegistryOverflow`).

Effects: `total_agents += 1`; a new `AgentIdentity` with `owner = ctx.sender()`, `reputation = 0`, `revoked = false`, both timestamps `clock.timestamp_ms()`; `AgentRegistered` emitted; the identity is **shared**; the assigned `agent_id` is returned.

#### `update_metadata`

```move
public fun update_metadata(_admin: &AdminCap, identity: &mut AgentIdentity, metadata_uri: String, clock: &Clock)
```

Admin only. Refuses on a revoked identity (`EAgentRevoked`) — revocation is terminal, so post-revocation edits would rewrite history. Validates the URI (`EMetadataTooLong`), writes `metadata_uri` and `updated_ms`, emits `AgentMetadataUpdated`.

#### `revoke_agent`

```move
public fun revoke_agent(_admin: &AdminCap, identity: &mut AgentIdentity, clock: &Clock)
```

The admin kill switch. **Idempotent**: if already revoked it returns without aborting, so a retried incident-response transaction cannot fail. Otherwise sets `revoked = true` and emits `AgentRevoked`. Irreversible.

#### `revoke_agent_as_owner`

```move
public fun revoke_agent_as_owner(identity: &mut AgentIdentity, clock: &Clock, ctx: &TxContext)
```

Owner path, for when the owner does not hold the `AdminCap` (custody or multisig). Asserts `ctx.sender() == identity.owner` (`ENotOwner`), then behaves exactly like `revoke_agent`, including idempotence. The identity is shared, so this field check — not object ownership — is what authenticates the caller.

#### `record_action`

```move
public fun record_action(identity: &mut AgentIdentity, kind: String, amount: u64, recipient: address, clock: &Clock, ctx: &TxContext)
```

Records an action (a payment, an approval, …). Asserts `ctx.sender()` is the identity's `owner` or its `agent` (`ENotAuthorized`), then `assert_active` (`EAgentRevoked`), then `reputation += 1` and `AgentAction` is emitted. It takes no `&AdminCap`: the identity owner and its agent are the only callers (§14.2).

#### `penalize`

```move
public fun penalize(_admin: &AdminCap, identity: &mut AgentIdentity, amount: u64, clock: &Clock)
```

Admin only. `reputation = max(0, reputation - amount)` (saturating, no underflow), emits `AgentPenalized` with `reputation_after`. The capability replaced an earlier `by: address` argument that was attacker-controlled and therefore spoofable.

### 1.8 Guards and read-only accessors

| Function | Signature | Semantics |
|---|---|---|
| `assert_active` | `(identity: &AgentIdentity)` | Aborts `EAgentRevoked` when revoked. The kill-switch entry point called by `spending_policy`. |
| `verify_agent` | `(identity: &AgentIdentity): bool` | `!revoked`. |
| `is_agent_active` | `(identity: &AgentIdentity): bool` | Alias of `verify_agent`, kept for the firewall's call sites. |
| `agent_id` / `owner_of` / `agent_of` | views | `u64` id, governing address, operational address. |
| `reputation` / `metadata_uri` | views | `u64`, `String`. |
| `is_revoked` / `created_ms` / `updated_ms` | views | `bool`, `u64`, `u64`. |
| `total_agents` | view on `&AgentRegistry` | Global id counter. |

Private helper: `is_valid_metadata(&String): bool` — `0 < length <= MAX_METADATA_LEN`.

Test-only: `share_registry_for_testing(ctx)` builds and shares a registry; `mint_admin_for_testing(ctx)` mints an `AdminCap`. Both exist because the runner skips `init`.

---

## 2. `spending_policy.move`

### 2.1 Purpose and the two settlement paths

`SpendingPolicy<T>` is the per-agent rulebook: per-transaction cap, 24 h budget, recipient allowlist, reversible pause flag, irreversible revoke latch, and a monotone `nonce`. `T` is a phantom type parameter, so the policy is *generic over the asset* rather than hard-wired to Circle's USDC package (`0xdba34672…::usdc::USDC` on mainnet, `0xa1ec7fc0…::usdc::USDC` on testnet).

**Path 1 — `check_and_update`, the atomic gate.** It validates the spend and debits the window in one call. It is meant to run in the same PTB as the coin movement:

```
PTB: [ spending_policy::check_and_update(policy, amount, recipient, clock, ctx) ,
       coin::split(&mut coin, amount),
       transfer::public_transfer(part, recipient) ]
```

An abort in the gate reverts the split and the transfer with it. This is the only on-chain mechanism in the package that makes a payment impossible without authorization, and it is the mechanism the current firewall uses. The function signature is deliberately unchanged from the frozen client contract (`firewall/src/sui/contracts.ts`), which is why this path checks the policy's own controls only.

**Path 2 — `generate_approval_proof`, the in-PTB receipt.** Issues an `ApprovalProof` after the *same* controls plus the identity binding and kill switch. The budget is debited at **issuance**. TRSLSCA-2: the proof has `key` without `store` or `drop`, so it cannot leave the PTB. The PTB must call `consume_approval_proof` on it, or the transaction fails with `UnusedValueWithoutDrop`. An unused proof cannot exist, so the window cannot keep a charge for one — see §8.3.

The identity-aware variant `check_and_update_with_identity` closes the gap on path 1: same controls plus `assert_identity_binding`. It is the recommended entry point for the Q1 2027 integration and requires no further `.move` change.

### 2.2 Constants

| Constant | Value | Purpose |
|---|---|---|
| `DAY_MS` | `86_400_000` | Length of the daily window. |
| `MAX_RECIPIENTS` | `128` | Hard cap on the allowlist, bounding the gas of every check. |
| `MAX_PROOF_VALIDITY_MS` | `300_000` | Longest proof lifetime a caller may request (5 minutes). |
| `MAX_SPEND_ENTRIES` | `64` | Cap on the rolling-window ledger. `record_spend` groups spends into buckets, so 64 buckets cover one day. |
| `BUCKET_MS` | `1_350_000` | NOTE 1: width of one ledger bucket, `DAY_MS / MAX_SPEND_ENTRIES` = 22.5 min. |

### 2.3 Abort codes

| Code | Name | Raised when |
|---|---|---|
| `1` | `ENotAgent` | `ctx.sender() != policy.agent` on a spend or proof path. |
| `2` | `EExceedsPerTx` | `amount > max_per_tx`, or `max_per_tx == 0` in `create_policy` / `set_limits`. |
| `3` | `EExceedsDaily` | `max_per_tx > max_daily` in configuration, or `window_spent > max_daily`, or `amount > max_daily - window_spent`. |
| `4` | `ERecipientNotAllowed` | `whitelist_required` and the recipient is not in `allowed_recipients`. |
| `5` | `EPolicyPaused` | The policy is paused (reversible freeze). |
| `6` | `EPolicyRevoked` | The policy is revoked; also raised by `bind_identity`, `add_recipient`, `remove_recipient`, `set_limits`, `pause_*` and `unpause_*` on a revoked policy. |
| `7` | `EInvalidAmount` | `amount == 0`. |
| `8` | `EZeroAddress` | Zero address as `agent` (creation) or as `recipient` (allowlist/check). |
| `9` | `ENotOwner` | Owner-gated pause/unpause caller is not `policy.owner`. |
| `10` | `EProofExpired` | `consume_approval_proof` after expiry. |
| `11` | `EIdentityMismatch` | Bound id differs from the supplied identity's, the identity's `agent` is not `policy.agent`, or the proof's `policy_id` / `agent_id` does not match the supplied policy. |
| `12` | `ETooManyRecipients` | Allowlist already holds `MAX_RECIPIENTS`. |
| `13` | `EIdentityNotBound` | Proof or identity-aware check on a policy with `identity_bound == false`. |
| `14` | `EValidityTooLong` | `validity_ms == 0` or `validity_ms > MAX_PROOF_VALIDITY_MS`. |
| `15` | `EIdentityRequired` | `check_and_update` (non-identity variant) on a policy with `identity_bound == true`; use `check_and_update_with_identity`. |
| `17` | `EIdentityOwnerMismatch` | `bind_identity`: the identity's `owner` is not `policy.owner`. |
| `18` | `EAlreadyBound` | `bind_identity`: the policy is already bound to a different identity id. |
| `19` | `EPausedByAdmin` | The owner path tries to pause or unpause a policy whose pause was set by the admin cap. |

Code `16` is unused: TRSLSCA-7 widened `total_spent` to `u128`, so `ESpendOverflow` was removed. Codes 17–19 keep their numbers.

### 2.4 Structures

#### `AdminCap`

```move
public struct AdminCap has key, store { id: UID }
```

Minted once in `spending_policy::init` to the publisher. A distinct type from `agent_identity::AdminCap`; holding one confers nothing in the other module.

#### `SpendingPolicy<phantom T>`

```move
public struct SpendingPolicy<phantom T> has key {
    id: UID,
    owner: address,
    agent: address,
    agent_identity_id: u64,
    identity_bound: bool,
    max_per_tx: u64,
    max_daily: u64,
    total_spent: u128,
    window_start_ms: u64,
    window_spent: u64,
    recent_spends: vector<SpendEntry>,
    allowed_recipients: vector<address>,
    whitelist_required: bool,
    paused: bool,
    revoked: bool,
    nonce: u64,
}
```

| Field | Meaning |
|---|---|
| `owner` | `create_policy` caller; authenticates `pause_policy_as_owner` / `unpause_policy_as_owner`. |
| `agent` | Operational address authorized to spend; compared with `ctx.sender()` and with `identity.agent`. |
| `agent_identity_id` | Bound identity id, `0` until `bind_identity`. |
| `identity_bound` | `true` once bound. Proof and identity-aware paths fail closed without it. |
| `max_per_tx`, `max_daily` | Limits in micro-units of `T` (USDC: 6 decimals). `max_per_tx <= max_daily` is validated on every write. |
| `total_spent` | Lifetime spend, `u128` (never reset). |
| `window_start_ms`, `window_spent` | Start of the trailing 24 h window at the last check, and the spend inside it. |
| `recent_spends` | One `SpendEntry { at_ms, amount }` per bucket inside the rolling window, at most 64. Each entry holds the sum of the spends whose bucket ends at `at_ms`. The sum of this vector is the authoritative budget figure. |
| `allowed_recipients` | Allowlist, `<= 128` entries, duplicate-free. |
| `whitelist_required` | When true, a recipient outside the list aborts (`ERecipientNotAllowed`). |
| `paused` | Reversible freeze (D14): no approval is issued while set. |
| `revoked` | Irreversible kill switch; `revoke` also zeroes both limits. |
| `nonce` | Incremented per issued proof; makes every proof unique. |

**Abilities:** `key` only. The `phantom T` is not stored, so no `Coin` or balance is touched. Shared object, not owned.

#### `ApprovalProof`

```move
public struct ApprovalProof has key {
    id: UID,
    policy_id: ID,
    policy_nonce: u64,
    agent_id: u64,
    agent: address,
    amount: u64,
    recipient: address,
    issued_at_ms: u64,
    expires_at_ms: u64,
}
```

`key` **without `store` or `drop`** (TRSLSCA-2): it cannot leave the minting PTB, cannot be copied and cannot be discarded. The only exit is `consume_approval_proof`, in that same PTB. There is no transfer function and no expiry path. It holds a copy of `policy_id` (an `ID`, not a reference).

### 2.5 Events

| Event | Fields | Emitted by |
|---|---|---|
| `PolicyCreated` | `policy_id, owner, agent, max_per_tx, max_daily, whitelist_required` | `create_policy` |
| `RecipientAdded` | `policy_id, recipient, allowlist_size` | `add_recipient` |
| `RecipientRemoved` | `policy_id, recipient, allowlist_size` | `remove_recipient` |
| `LimitsUpdated` | `policy_id, max_per_tx, max_daily` | `set_limits` |
| `PolicyRevoked` | `policy_id, agent` | `revoke` |
| `PolicyPaused` / `PolicyUnpaused` | `policy_id` | `pause_*` / `unpause_*` |
| `IdentityBound` | `policy_id, agent_id` | `bind_identity` |
| `SpendApproved` | `policy_id, agent, amount, recipient, window_spent, nonce` | `validate_and_debit` (both settlement paths) |
| `ApprovalProofIssued` | `policy_id, proof_id, agent_id, amount, recipient, expires_at_ms, nonce` | `generate_approval_proof` |
| `ApprovalProofConsumed` | `policy_id, proof_id, amount, recipient` | `consume_approval_proof` |

All are `has copy, drop`. `SpendApproved` on the proof path carries the *pre-increment* nonce; `ApprovalProofIssued` carries the incremented one.

### 2.6 `init`

```move
fun init(ctx: &mut TxContext)
```

Transfers a fresh `AdminCap` to the publisher. Nothing else: policies are created explicitly, one per agent.

### 2.7 Admin configuration

| Function | Signature (abridged) | Behaviour and aborts |
|---|---|---|
| `create_policy<T>` | `(_admin: &AdminCap, agent, max_per_tx, max_daily, whitelist_required, clock, ctx)` | Validates `agent != 0` (`EZeroAddress`), `max_per_tx > 0` (`EExceedsPerTx`), `max_per_tx <= max_daily` (`EExceedsDaily`). `owner = ctx.sender()`, `identity_bound = false`, empty allowlist, `paused = revoked = false`, `window_start_ms = now`. Emits `PolicyCreated`, shares the object. |
| `bind_identity<T>` | `(_admin: &AdminCap, policy, identity: &AgentIdentity, ctx)` | Refuses on `revoked` (`EPolicyRevoked`); requires `identity.owner_of() == policy.owner` (`EIdentityOwnerMismatch`) and, when already bound, the same id (`EAlreadyBound`); requires `identity.agent_of() == policy.agent` (`EIdentityMismatch`); calls `agent_identity::assert_active` (propagates `EAgentRevoked`); stores `agent_identity_id` and sets `identity_bound = true`; emits `IdentityBound`. Binding is **one-way**: once bound, only the same id may be passed again (any other id aborts `EAlreadyBound`), and there is no rebind path. Operator tooling must pass the identity **object id**, not only the agent address. |
| `add_recipient<T>` | `(_admin: &AdminCap, policy, recipient)` | Refuses on `revoked`; rejects `@0x0` (`EZeroAddress`); **idempotent** for an existing entry; enforces `MAX_RECIPIENTS` (`ETooManyRecipients`); appends; emits `RecipientAdded`. |
| `remove_recipient<T>` | `(_admin: &AdminCap, policy, recipient)` | Refuses on `revoked`; `swap_remove` by index, **order not preserved**; silently no-ops when absent; emits `RecipientRemoved` only on removal. |
| `set_limits<T>` | `(_admin: &AdminCap, policy, max_per_tx, max_daily)` | Refuses on `revoked` — a kill switch must not be reversible by resetting limits. Re-validates both invariants. Does **not** clamp `window_spent`: lowering `max_daily` below the current `window_spent` leaves the policy unable to spend until the window rolls (the `window_spent <= max_daily` assertion in `validate_and_debit` fires). |
| `revoke<T>` | `(_admin: &AdminCap, policy)` | Idempotent latch: `revoked = true`, `max_daily = 0`, `max_per_tx = 0`, emits `PolicyRevoked`. Irreversible. |
| `pause_policy<T>` | `(_admin: &AdminCap, policy)` | Reversible freeze via `pause_internal`: refuses on `revoked`, sets `paused = true`, emits `PolicyPaused`. Limits untouched. |
| `pause_policy_as_owner<T>` | `(policy, ctx)` | Same effect, authenticated by `ctx.sender() == policy.owner` (`ENotOwner`). Aborts with `EPausedByAdmin` if the admin already set the pause, so the owner cannot clear the flag by re-pausing. Exists so an owner whose cap is held by custody/multisig can still stop spending. |
| `unpause_policy<T>` | `(_admin: &AdminCap, policy)` | Refuses on `revoked` (`EPolicyRevoked`), clears `paused` and `paused_by_admin`, emits `PolicyUnpaused`. |
| `unpause_policy_as_owner<T>` | `(policy, ctx)` | Owner path, same restrictions plus `EPausedByAdmin`: the owner cannot lift a pause the admin set. Only the admin cap clears `paused_by_admin`. |

`pause_internal<T>` is private and shared by both pause entry points.

### 2.8 Settlement path 1 — `check_and_update` and `check_and_update_with_identity`

```move
public fun check_and_update<T>(
    policy: &mut SpendingPolicy<T>, amount: u64, recipient: address,
    clock: &Clock, ctx: &TxContext,
)

public fun check_and_update_with_identity<T>(
    policy: &mut SpendingPolicy<T>, identity: &AgentIdentity, amount: u64,
    recipient: address, clock: &Clock, ctx: &TxContext,
)
```

Order of checks:

| # | Assertion | Abort |
|---|---|---|
| 1 | `ctx.sender() == policy.agent` | `ENotAgent` (1) |
| 2 | *(identity variant only)* `identity_bound`, bound id matches, `identity.agent == policy.agent` | `EIdentityNotBound` (13) / `EIdentityMismatch` (11) |
| 2a | *(non-identity variant only)* `!identity_bound` — fail closed once the policy is bound, so the kill switch cannot be skipped | `EIdentityRequired` (15) |
| 3 | *(identity variant only)* `agent_identity::assert_active(identity)` — **last**, so a revoked agent always aborts here | `EAgentRevoked` (2, from `agent_identity`) |
| 4 | `!revoked` | `EPolicyRevoked` (6) |
| 5 | `!paused` | `EPolicyPaused` (5) |
| 6 | `amount > 0` | `EInvalidAmount` (7) |
| 7 | `recipient != @0x0` | `EZeroAddress` (8) |
| 8 | window roll: drop every `recent_spends` entry outside `(now - 24h, now]`, then set `window_spent` to the sum of the rest and `window_start_ms = now - 24h` | — |
| 9 | `amount <= max_per_tx` | `EExceedsPerTx` (2) |
| 10 | `window_spent <= max_daily` then `amount <= max_daily - window_spent` | `EExceedsDaily` (3) |
| 11 | if `whitelist_required`: `allowed_recipients.contains(&recipient)` | `ERecipientNotAllowed` (4) |

On success: the spend is appended to `recent_spends`, `window_spent += amount`, `total_spent += (amount as u128)`, `SpendApproved` emitted. The budget is debited **before** the coin moves in the PTB; an abort anywhere later in the PTB reverts the debit too.

### 2.9 Settlement path 2 — the `ApprovalProof` lifecycle

#### `generate_approval_proof`

```move
public fun generate_approval_proof<T>(
    policy: &mut SpendingPolicy<T>, identity: &AgentIdentity, amount: u64,
    recipient: address, validity_ms: u64, clock: &Clock, ctx: &mut TxContext,
): ApprovalProof
```

Runs the same control sequence as `check_and_update_with_identity` (sender, binding, kill switch, policy state, budget, allowlist), debits the window via `validate_and_debit`, increments `policy.nonce`, then builds the proof with `policy_id`, `policy_nonce`, `agent_id = policy.agent_identity_id`, `agent = ctx.sender()`, `amount`, `recipient`, `issued_at_ms = now`, `expires_at_ms = now + validity_ms`. Emits `SpendApproved` then `ApprovalProofIssued`, and returns the proof.

`validity_ms` must be greater than `0` and at most `MAX_PROOF_VALIDITY_MS` (300,000 ms); otherwise the call aborts with `EValidityTooLong`. `now + validity_ms` is an unchecked add (§14.4). Budget spent on an unused or expired proof is not refunded — the policy fails closed instead of returning capacity.

#### `consume_approval_proof`

```move
public fun consume_approval_proof<T>(
    policy: &SpendingPolicy<T>, identity: &AgentIdentity,
    proof: ApprovalProof, clock: &Clock,
)
```

TRSLSCA-1: settlement re-reads the live state before it burns the proof. It aborts unless all six hold:

1. `proof.policy_id == object::id(policy)` (`EIdentityMismatch`);
2. `!policy.revoked` (`EPolicyRevoked`);
3. `!policy.paused` (`EPolicyPaused`);
4. `proof.agent_id == identity.agent_id` (`EIdentityMismatch`);
5. the identity is active (`assert_active`, `EAgentRevoked`);
6. if `policy.whitelist_required` is set, `proof.recipient` is still on the allowlist (`ERecipientNotAllowed`) — HackenProof pre-mainnet note 2.

It then asserts `clock.timestamp_ms() <= proof.expires_at_ms` (`EProofExpired`), emits `ApprovalProofConsumed { policy_id, proof_id, amount, recipient }`, destructures and `object::delete`s the `UID`. Single use is enforced by the type system: the object is destroyed, so the same proof cannot be presented twice.

The proof is an atomic, in-PTB receipt (TRSLSCA-2). It has `key` without `store` or `drop`, so it can only be consumed in the PTB that minted it. `expire_approval_proof` was removed: a proof can never outlive its PTB, so there is no expiry path. The checks do **not** include the budget: it ran at issuance. Since note 2 they **do** re-read the allowlist when `whitelist_required` is set, so a recipient removed during the remaining TTL cannot settle. The consumer must still compare `proof_amount` and `proof_recipient` with the payment (§8).

### 2.10 Internal helpers

| Helper | Semantics |
|---|---|
| `validate_and_debit<T>(policy, amount, recipient, clock)` | The shared control sequence of §2.8 steps 4–11 plus the debit and `SpendApproved`. Private. |
| `assert_identity_binding<T>(policy, identity)` | `identity_bound` → id equality → `identity.agent == policy.agent` → `assert_active` (last, so revocation wins). Private. |
| `pause_internal<T>(policy)` | `!revoked` → `paused = true` → `PolicyPaused`. Private. |

### 2.11 Read-only accessors

Policy: `max_per_tx`, `max_daily`, `window_spent`, `total_spent`, `agent_of`, `owner_of`, `is_paused`, `is_revoked`, `identity_bound`, `agent_identity_id`, `nonce`, `window_start_ms`, `whitelist` (returns a copy of the vector), `whitelist_contains(&address)`.

Proof: `proof_amount`, `proof_recipient`, `proof_agent_id`, `proof_policy_id`, `proof_expires_at_ms`, `proof_is_valid(&SpendingPolicy<T>, &AgentIdentity, &Clock)` (returns `false` if any TRSLSCA-1 check fails).

Test-only: `mint_admin_for_testing(ctx)`, `share_policy_for_testing<T>(…)` (a thin wrapper over `create_policy`).

---

## 3. Inter-Module Interaction

### 3.1 Flow

```
                           ┌───────────────────────────┐
  publisher ── init ──────►│ AgentRegistry (shared)    │
                           │ AdminCap (agent_identity) │
                           └───────────┬───────────────┘
                                       │ register_agent(agent, uri, clock)
                                       ▼
                           ┌───────────────────────────┐
                           │ AgentIdentity (shared)    │
                           │ agent_id, owner, agent,   │
                           │ revoked                   │
                           └───────┬───────────┬───────┘
                                   │           │
  publisher ── init ──► AdminCap (spending_policy)
        │                          │           │
        ├── create_policy ──► SpendingPolicy<T> (shared)
        ├── bind_identity(policy, identity) ◄──┘  (stores agent_identity_id, identity_bound)
        ├── add_recipient / remove_recipient / set_limits
        ├── pause_policy / unpause_policy / revoke
        │
  agent (ctx.sender == policy.agent)
        ├── check_and_update_with_identity(policy, identity, …)
        │        └─ assert_identity_binding → agent_identity::assert_active
        └── generate_approval_proof(policy, identity, …) ──► ApprovalProof
                    └── consume_approval_proof(policy, identity, proof, clock)   [same PTB]
```

### 3.2 Functions of `agent_identity` called by `spending_policy`

`spending_policy.move` imports `agent_identity::{Self, AgentIdentity}` and calls exactly three functions:

| Called function | Where | Purpose |
|---|---|---|
| `agent_identity::agent_id(identity)` | `bind_identity`, `assert_identity_binding` | Read the bound id. |
| `agent_identity::agent_of(identity)` | `bind_identity`, `assert_identity_binding` | Require the identity's operational address to equal `policy.agent`. |
| `agent_identity::assert_active(identity)` | `bind_identity`, `assert_identity_binding` | Kill switch; abort `EAgentRevoked` (2). |

This is a **compile-time package dependency**, not a value comparison: a policy cannot be bound to a non-existent identity, and a revoked identity cannot be bound or used to obtain an approval. Binding requires `&AgentIdentity`, so the caller must pass a real shared object.

### 3.3 Data shared between the modules

| Datum | Where it lives | Relationship |
|---|---|---|
| `agent_identity_id: u64` | `SpendingPolicy` (copy) and `AgentIdentity.agent_id` | Copied at `bind_identity`; compared on every identity-aware path. |
| `agent: address` | both objects | Must be equal for binding and for every identity-aware check. |
| `revoked` | `AgentIdentity.revoked` (identity) and `SpendingPolicy.revoked` (policy) | **Two independent kill switches.** Revoking the identity blocks identity-aware paths immediately; it does not set `policy.revoked`. `check_and_update` (non-identity variant) now fails closed on a bound policy (`EIdentityRequired`), so the only spendable policy on that path is an unbound one, which never had an identity to revoke (§14.5). |
| Limits, allowlist, counters, pause | `SpendingPolicy` only | Never read by `agent_identity`. |
| Reputation, metadata | `AgentIdentity` only | Never read by `spending_policy`. |

---

## 4. State Invariants

Properties of every reachable state, established by reading the code and exercised by the 61 unit tests (§15).

### 4.1 Invariants that hold

| ID | Invariant | Why |
|---|---|---|
| **INV-1** | `window_spent <= max_daily` for every live policy, and `window_spent` equals the sum of `recent_spends`. | `roll_window` sets `window_spent` to the exact in-window sum, `+ amount` is guarded by `amount <= max_daily - window_spent`, and `set_limits` can lower `max_daily` below the current spend — that state is caught by the `window_spent <= max_daily` assertion before any further debit. |
| **INV-2** | Every `SpendApproved.amount <= max_per_tx` **at the time of the event**. | `max_per_tx` is written only by `create_policy` and `set_limits`, both of which validate `max_per_tx > 0` and `max_per_tx <= max_daily`; the amount assertion precedes the charge. |
| **INV-3** | `max_per_tx <= max_daily` after every configuration call. | Both writers assert it. |
| **INV-4** | `allowed_recipients` is duplicate-free and has at most `MAX_RECIPIENTS` entries. | `add_recipient` returns early on `contains`, and asserts the length before pushing; only `remove_recipient` shrinks it. |
| **INV-5** | `agent_identity_id` and `agent` change at most once, and only to a matching pair. | `bind_identity` is the only writer of the id, requires `identity.agent_of() == policy.agent`, and `agent` itself is never written after creation. |
| **INV-6** | A policy with `identity_bound == true` is bound to an identity that was active at binding time. | `bind_identity` calls `assert_active`; a revoked identity can never be bound. |
| **INV-7** | `revoked` is monotone (`false → true`) in both modules; no function clears it. | `revoke`, `revoke_agent`, `revoke_agent_as_owner` are the only writers and all assign `true`. |
| **INV-8** | A revoked policy can never spend again. | `revoke` zeroes both limits **and** latches `revoked`; every spend and configuration path asserts `!revoked`. |
| **INV-9** | A `SpendingPolicy` / `AgentIdentity` can be neither copied nor destroyed, so one creation yields exactly one budget and one identity. | `key` only, no `copy`/`drop`, no destructor outside the module. |
| **INV-10** | Every identity-aware approval is preceded by `agent_identity::assert_active`. | `assert_identity_binding` is called by `check_and_update_with_identity` and `generate_approval_proof`, and `assert_active` is its last step. |
| **INV-11** | An `ApprovalProof` authorizes exactly one `(policy, recipient, amount)` pair and can be consumed at most once. | Fields are immutable, `key` without `drop`, and `consume_approval_proof` deletes the `UID`. `consume_approval_proof` compares the proof's `policy_id` and `agent_id` with the supplied policy and identity before it burns the proof. |
| **INV-12** | A failed check leaves the policy untouched (no partial debit, no window roll). | Sui reverts the whole transaction on abort, including the roll and the increments. |

### 4.2 Boundaries that are **not** invariants

| Assumed property | Status | Evidence |
|---|---|---|
| Revoking the identity blocks **every** spending path | **False** — only identity-aware paths consult it; the legacy gate does not take an identity and now fails closed on a bound policy | `check_and_update` aborts with `EIdentityRequired` when `identity_bound` (§14.5). |
| `window_spent` equals USDC actually moved | **False** | It counts approvals; the module never sees a `Coin`. |
| A proof is a Circle-verifiable authorization | **False** — it is an internal capability | §8, §14.1. |
| The daily window is a strict rolling 24 h | **True** | Every spend is stored with its timestamp; the budget is the sum of the spends inside `(now - 24h, now]`, so no set of spends less than 24 h apart can exceed `max_daily` (§14.4). |
| `reputation` is an independently verified score | **False** | Only the identity owner or its agent may record, but the score is self-reported (§14.2). |
| An agent can rotate its key in place | **False** | `agent` is immutable; rotation needs a new identity and a new policy. |
| The published bytecode is the audited bytecode forever | **False by default** | The `UpgradeCap` is unconstrained (§10). |

---

## 5. Authorization

Authorization is **field-based**, not ownership-based, because both objects are shared. There is no `friend`, no `Publisher`, no dynamic field and no address comparison against a stored admin (the capability replaced that pattern).

| Function | Gate | Caller |
|---|---|---|
| `agent_identity::register_agent` | none (permissionless) | anyone |
| `agent_identity::update_metadata` | `&AdminCap` | cap holder |
| `agent_identity::revoke_agent` | `&AdminCap` | cap holder |
| `agent_identity::revoke_agent_as_owner` | `ctx.sender() == identity.owner` | identity owner |
| `agent_identity::record_action` | `ctx.sender() == identity.owner` or `identity.agent`, and `!revoked` | identity owner or its agent (§14.2) |
| `agent_identity::penalize` | `&AdminCap` | cap holder |
| `spending_policy::create_policy` | `&AdminCap` | cap holder |
| `spending_policy::bind_identity`, `add_recipient`, `remove_recipient`, `set_limits`, `revoke`, `pause_policy`, `unpause_policy` | `&AdminCap` | cap holder |
| `spending_policy::pause_policy_as_owner`, `unpause_policy_as_owner` | `ctx.sender() == policy.owner` | policy owner |
| `spending_policy::check_and_update*`, `generate_approval_proof` | `ctx.sender() == policy.agent` | the agent's operational address |
| `spending_policy::consume_approval_proof` | none — possession of the proof, plus the supplied policy must be live and match the proof, and its identity must be active and match | the agent, in the PTB that minted the proof |
| Views | none | anyone |

**Two roles per identity.** `owner` governs (metadata, revocation, penalization); `agent` spends. They may be the same address, and nothing requires them to differ.

---

## 6. Capability Model

### 6.1 Governance capabilities

Two `AdminCap` types exist, one per module, both minted in that module's `init` and both `key, store`:

- `agent_firewall::agent_identity::AdminCap` — companies the identity registry.
- `agent_firewall::spending_policy::AdminCap` — companies policies.

They are **deliberately separate**: neither type is accepted by the other module, so a compromise of one governance key does not silently grant the other's powers. A deployment that wants one operator for both must hand both caps to the same address (a multisig, ideally).

`key, store` (no `copy`, no `drop`) means the cap can be moved — to a multisig or a custody solution — but not duplicated or discarded.

### 6.2 `ApprovalProof` as a capability

`ApprovalProof` has `key` without `store` or `drop` (TRSLSCA-2). It cannot leave the minting PTB, cannot be copied and cannot be discarded: the only exit is `consume_approval_proof`, in the same PTB. There is no transfer function and no expiry path. It carries data (amount, recipient) that the consumer must check.

### 6.3 Hot-potato comparison

A strict hot potato has no ability that lets it survive the transaction. `ApprovalProof` is that: `key` only, no `store`, no `drop`. Consumption therefore happens inside the PTB that minted the proof. Settlement in a later transaction is not supported (TRSLSCA-2); use path 1 (`check_and_update` in the same PTB as the transfer), which needs no object at all.

---

## 7. Shared Objects and Sponsored Transactions

Both `AgentIdentity` and `SpendingPolicy<T>` are shared with `transfer::share_object`. `AgentRegistry` is shared in `init`. Consequences:

1. **Any sender may pass them as inputs.** Sui's ownership rule stops applying, so every privileged action must authenticate through a field (`owner`, `agent`) or a capability. That is what the module does.
2. **The agent can act autonomously.** The policy is not held by the principal's wallet, so the agent's own address can submit `check_and_update` / `generate_approval_proof` without the principal signing each payment. The old owned-policy design could not do this.
3. **The admin can revoke while the agent holds the identity.** Sharing is what makes the kill switch reachable at all.
4. **Sequencing.** A shared object cannot be used in the transaction that creates it; it must be used from the *next* transaction onwards (the unit tests reflect this: they advance the scenario before taking a shared object).
5. **Sponsored transactions.** Sui separates the **sender** (who authorizes and whose address `ctx.sender()` returns) from the **gas owner** (who pays the fee, in SUI). Because these objects are shared and authorization is field-based, Truslay can sponsor gas for an agent transaction: the agent's address signs, Truslay pays, and `ctx.sender()` is still the agent — the policy check is unaffected. Sponsorship never grants authority and never touches the USDC budget (§8.4).
6. **Contention.** A shared object is a serialization point: concurrent spends under one policy queue on it, and a busy policy can hit object contention. Per-agent policies keep the blast radius small.

---

## 8. Circle USDC Settlement Architecture

### 8.1 What the contracts do and do not do

The contracts **generate authorization**; they do not transfer USDC. No module imports `sui::coin`, holds a balance, splits or joins a `Coin`, or references Circle's package. USDC movement happens in the settlement path, and only through path 1: the firewall PTB. The `ApprovalProof` of path 2 is an in-PTB receipt and cannot authorize a transfer in a later transaction.

`T` is a phantom type parameter, so nothing in the package pins Circle's package id. Both the current firewall (path 1) and a future integration can instantiate the policy for Circle USDC without a code change:

| Network | Circle USDC type |
|---|---|
| Mainnet | `0xdba34672e30cb065b1f93e3ab55318768fd6fef66c15942c9f7cb846e2f900e7::usdc::USDC` |
| Testnet | `0xa1ec7fc00a6f40db9693ad5d0c193ad3906494428cf252621037bd7117e29::usdc::USDC` |

The unit tests use `mock_usdc::MOCK_USDC` (a test-only currency created from a one-time witness) to exercise the generic type without a network dependency.

### 8.2 The atomic gate (path 1)

```
PTB (one transaction, atomic):
  1. spending_policy::check_and_update_with_identity(policy, identity, amount, recipient, clock, ctx)
  2. coin::split(&mut usdc_coin, amount)
  3. transfer::public_transfer(split_coin, recipient)
```

If step 1 aborts, steps 2–3 never commit. The guarantee is *same-PTB atomicity*, not a signature: there is no artifact to replay, and no window in which an approval exists without the payment. This is the path the current firewall uses and the only path that makes a payment impossible without authorization.

### 8.3 The proof path (path 2)

```
One PTB (atomic):
  1. generate_approval_proof(policy, identity, amount, recipient, validity_ms, clock, ctx) → ApprovalProof
     (budget debited here)
  2. verify proof_* views
  3. consume_approval_proof(policy, identity, proof, clock)
```

The proof is an atomic, in-PTB receipt. It has `key` without `store` or `drop`, so it cannot leave the transaction and cannot be discarded: the PTB either consumes it or fails with `UnusedValueWithoutDrop`. `expire_approval_proof` was removed because a proof can never outlive its PTB.

It is not a signature Circle verifies, and on Sui there is no ERC-20-style allowance: Circle's `usdc::USDC` exposes no `approve` entry point. It is an on-chain record that the controls passed for that amount and recipient inside that PTB. A payment still happens through path 1; a proof cannot authorize a transfer in a later transaction.

### 8.4 Gas, decimals, budget

- All amounts are `u64` micro-units. USDC on Sui has 6 decimals: `$0.01 = 10_000`, `$1 = 1_000_000`, `$50 = 50_000_000`.
- The policy has no decimals logic, no price feed and no knowledge of the coin type; the settlement layer is responsible for passing USDC amounts to a USDC-typed policy.
- Gas is paid in SUI by the sender or the sponsor, never from the policy budget.
- The budget is debited at approval time, not at settlement. An abandoned proof burns its budget for the window: the policy fails closed rather than returning capacity.

---

## 9. Gas and Complexity

| Property | Finding |
|---|---|
| Loops | Exactly two, both bound: `validate_and_debit` has none; allowlist membership is `vector::contains` (linear in `<= 128` entries); `remove_recipient` uses `index_of` + `swap_remove`. No recursion, no dynamic fields, no `Table`. |
| Allowlist bound | `MAX_RECIPIENTS = 128`, enforced in `add_recipient`. This removes the unbounded-growth failure mode of the previous version. |
| Per-check cost | O(n) in allowlist size only when `whitelist_required` is set; otherwise constant. |
| Configuration cost | `add_recipient` scans (`contains`) then pushes: O(n²) to fill a policy, paid once by the admin and bounded by 128. |
| Proof cost | One object creation and two events per proof, inside one PTB. No proof can outlive its PTB, so there is no object to clean up later. |
| Contention | Every spend serializes on the shared policy object (§7, item 6). |
| Worst-case inputs | `metadata_uri` is capped at 512 bytes; `kind` in `record_action` is an unbounded `String` (caller-paid; only the identity owner or agent may call it). |

---

## 10. Upgradeability and Mutability

| Item | Value |
|---|---|
| `published-at` / `original-id` | absent — the package has never been published (`agent_firewall = "0x0"`) |
| `UpgradeCap` references | none; the package never imports `sui::package` |
| Code constraining upgrades | none |
| Structs with `store` | `AdminCap` in both modules. `AgentRegistry`, `AgentIdentity`, `SpendingPolicy` and `ApprovalProof` are `key`-only. |
| Default upgrade policy at publish | `compatible` (CLI default) unless the publisher chooses otherwise |

Whoever holds the `UpgradeCap` can publish a *compatible* upgrade: existing struct layouts cannot change, but function bodies can, and new code can write the private fields of existing objects, because the upgraded module is still that module. Every invariant in §4 is therefore a property of *this source version*, not of the deployed package. The only way to freeze the audited bytecode is to publish as immutable (burning the cap), which also forbids fixes. Otherwise the cap should sit behind a multisig and a timelock, and the chosen policy should be stated in the audit report.

Because the policy and identity objects are shared and `key`-only, third-party code cannot move or wrap them with `public_transfer`. `ApprovalProof` is the deliberate exception: it carries `store` so the settler can receive it. The mutability surface is the upgrade path, not object transfer of the policy.

---

## 11. Dependencies

Only the Sui framework and the Move standard library.

| Module | Used by | Provides |
|---|---|---|
| `std::string` | `agent_identity` | `String`, `string::length`. |
| `std::vector` | both | `contains`, `length`, `push_back`, `index_of`, `swap_remove`. |
| `sui::clock` | both | `Clock`, `clock::timestamp_ms` (system object `0x6`). |
| `sui::event` | both | `event::emit`. |
| `sui::object` | both | `object::new`, `object::id`, `object::delete`; `UID`, `ID`. |
| `sui::transfer` | both | `share_object`, `public_transfer` (the `AdminCap`s). |
| `sui::tx_context` | both | `TxContext`, `ctx.sender()`. |

`sources/mock_usdc.move` (test fixture, out of scope) additionally uses `sui::coin` and `sui::package` (one-time witness).

From `Move.toml`:

```toml
[package]
name = "agent_firewall"
edition = "2024.beta"
license = "BSL-1.1"
authors = ["Decisium"]

[dependencies]
Sui = { git = "https://github.com/MystenLabs/sui.git", subdir = "crates/sui-framework/packages/sui-framework", rev = "framework/testnet" }

[addresses]
agent_firewall = "0x0"
```

`Move.lock` (version 4, environment `testnet`) pins both `Sui` and `MoveStdlib` to `25e8dad32548bef9386a084f45e5ef233817d81b`. The address is `0x0`: the package is unpublished, so no on-chain object exists yet and no `Published.toml` is present.

---

## 12. Build, Version and Tests

| Item | Value |
|---|---|
| Edition | Move 2024 (`edition = "2024.beta"`) |
| Syntax | `public struct`, `public fun`, method syntax (`policy.allowed_recipients.contains(&r)`), `vector[]` |
| Sui CLI used for verification | `sui 1.85.2-e36218779b8c` (official `mainnet-v1.85.2` release binary) |
| Framework (declared) | `rev = "framework/testnet"` (a branch) |
| Framework (resolved) | `25e8dad32548bef9386a084f45e5ef233817d81b` (`Move.lock`) |
| Package address | `0x0` (unpublished) |
| Build | `sui move build` → exit 0, 20 linter warnings, no errors |
| Tests | `sui move test` → `Test result: OK. Total tests: 61; passed: 61; failed: 0`, exit 0 |

Warnings are style-only (with one informational note) and none was fixed (the code is frozen): `WC02021` duplicate alias ×12, `WC09001` unused alias ×4, `WC09002` unused parameter (`bind_identity`'s `ctx`) ×1, `WC04037` deprecated `coin::create_currency` in `mock_usdc` ×1. In total 18 warnings, none fixed for the frozen code that was audited; the TRSLSCA-6 deletion removed `WC09011`, so the current build prints 18.

Reproduce:

```bash
sui --version          # 1.85.2-e36218779b8c
sui move build
sui move test
```

Verbatim output and per-test results: [`docs/TEST_REPORT.md`](docs/TEST_REPORT.md). Edge-case mapping: [`docs/COVERAGE_MATRIX.md`](docs/COVERAGE_MATRIX.md).

---

## 13. Worked Example

Two flows, both starting from a published package with the caps held by a governance multisig.

### 13.1 Onboarding

```move
// 1. Tx by the agent's operator (permissionless registration). $identity is shared; usable from the next tx.
agent_identity::register_agent($registry, @0xAGENT, b"https://truslay.io/agents/42".to_string(), @0x6, ctx);
// → AgentRegistered { agent_id: 1, owner: <sender>, agent: @0xAGENT }

// 2. Tx by the cap holder. 50 USDC per payment, 500 USDC per day, allowlist enforced.
spending_policy::create_policy<USDC>($admin_sp, @0xAGENT, 50_000_000, 500_000_000, true, @0x6, ctx);
// → PolicyCreated; policy shared; empty allowlist ⇒ every recipient denied until step 4

// 3. Tx by the cap holder. Bind the policy to identity #1 (must be active and own @0xAGENT).
spending_policy::bind_identity<USDC>($admin_sp, $policy, $identity, ctx);
// → IdentityBound { agent_id: 1 }

// 4. Tx by the cap holder. Allowlist the payee.
spending_policy::add_recipient<USDC>($admin_sp, $policy, @0xPAYEE);
```

### 13.2 Payment through the atomic gate

```move
// One PTB, signed by @0xAGENT (gas sponsored by Truslay).
spending_policy::check_and_update_with_identity<USDC>(
    $policy, $identity, 12_000_000, @0xPAYEE, @0x6, ctx,
);
let part = coin::split(&mut $usdc, 12_000_000, ctx);
transfer::public_transfer(part, @0xPAYEE);
// Any abort in the first call reverts the split and the transfer.
// Success: window_spent = 12_000_000, SpendApproved emitted.
```

### 13.3 Payment through a proof

```move
// Agent tx: budget is debited here; proof valid for 5 minutes.
let proof = spending_policy::generate_approval_proof<USDC>(
    $policy, $identity, 12_000_000, @0xPAYEE, 300_000, @0x6, ctx,
);

// Same PTB: consume the receipt. The call re-checks proof.policy_id,
// proof.agent_id, and that the policy is live and the identity active.
spending_policy::consume_approval_proof<USDC>($policy, $identity, proof, @0x6);
```

### 13.4 Incident response

```move
// Immediate, reversible: stop issuing approvals, keep the configuration.
spending_policy::pause_policy<USDC>($admin_sp, $policy);        // or pause_policy_as_owner($policy, ctx)

// Identity kill switch: blocks every identity-aware path at once.
agent_identity::revoke_agent($admin_id, $identity, @0x6);        // or revoke_agent_as_owner($identity, @0x6, ctx)

// Terminal: zero the limits and latch the policy.
spending_policy::revoke<USDC>($admin_sp, $policy);
```

---

## 14. Known Limitations

Stated plainly, because the audit must not assume a guarantee the code does not provide.

### 14.1 An `ApprovalProof` is an in-PTB receipt, not a Circle-verified signature

The proof is an atomic, in-PTB receipt (TRSLSCA-2): it cannot leave the transaction that minted it, and a later transaction cannot use it. Sui has no ERC-20 allowance and Circle's `usdc::USDC` exposes no `approve`, so nothing at the Circle level consumes or verifies the proof. Any integration that treats a proof as permission to skip the atomic gate removes the only on-chain enforcement in the package (§8.2). Note 2 adds the allowlist re-check at consume (when `whitelist_required` is set), so a recipient removed during the remaining TTL cannot settle. The budget is still not re-checked, because it was charged at issuance.

### 14.2 `record_action` is self-reported, not independently verified

Only the identity's `owner` or its `agent` may call it (`ENotAuthorized`), and it requires `!revoked`. A third party cannot increment another identity's `reputation` or emit a fabricated `AgentAction`. The score is still self-reported: the owner and the agent control what they record, and `penalize` (admin-only) is the admin cap holder's correction. Treat `reputation` as a hint, never as an independently verified score.

### 14.3 No credential on-chain

This version stores no API-key hash: identity is `owner` + `agent` addresses only. Off-chain authentication of the agent is the firewall's job; on-chain, the agent's authority is its signature over a transaction whose `ctx.sender()` equals `policy.agent`. There is consequently no on-chain evidence of key rotation, and `agent` is immutable by design.

### 14.4 Time and arithmetic edges

- The daily limit is a strict rolling 24 h window: every spend counts for 24 h and then stops counting, so no set of spends less than 24 h apart can exceed `max_daily`. There is **no fixed window and no reset point**: `roll_window` recomputes the budget from the stored buckets on every check. NOTE 1: spends are grouped into buckets of `BUCKET_MS` (22.5 min) stamped with the bucket **end** and are never merged, so a spend counts for at least 24 h and at most 24 h + 22.5 min. The over-count is bounded and fail-closed: it can deny a spend, never allow one that the exact ledger denies. This replaces the old merge, whose entry kept the newer timestamp and could keep old amounts counted for up to a full day. This is TRSLSCA-8 option 2 ("move to a sliding window"); the report's option 1 ("keep the fixed window as documented") does not apply to this branch, because the fixed reset was removed in `baa01d8`.
- `now + validity_ms` is an unchecked `u64` addition; it overflows only after ~584 million years of clock time.
- `validity_ms = 0` is rejected at generation (`EValidityTooLong`), so a proof that is expired at issuance cannot be minted.
- `set_limits` can lower `max_daily` below the current `window_spent`; the policy then cannot spend until the window rolls. That is a fail-closed state, not a bypass, but it is a configuration footgun.

### 14.5 Two kill switches, two scopes

`check_and_update` (path 1, no identity) checks `policy.revoked` / `policy.paused` but **not** `identity.revoked`; it cannot, because it takes no identity. It now fails closed (`EIdentityRequired`) on a policy that is bound to an identity, so the kill switch cannot be skipped on a bound policy. An unbound policy has no identity to revoke and remains spendable through this path. `check_and_update_with_identity`, `generate_approval_proof` and `bind_identity` all consult the identity. The identity-aware variant is the recommended entry point for the Q1 2027 integration (§13.4).

### 14.6 Governance is a capability without a built-in policy

Nothing constrains who holds either `AdminCap`, how many exist, or whether the `UpgradeCap` is burned. Both caps are minted to the publisher at `init`; a production deployment should move them to a multisig and decide the upgrade policy before publishing (§10).

The global `AdminCap` is a centralized control point. In production, this capability will be held by a multisig or governance object to mitigate the risk of a single point of failure, as recommended by HackenProof. TRSLSCA-6 removed the unused `governor` field, the `governor()` view and the `ENotAdmin` constant, so possession of the cap is the only authority and no address field is written and never read.

### 14.7 Design decision: `policy.owner` is immutable

`create_policy` writes `owner` once and no function rewrites it. There is no `set_owner`. `owner` authenticates the two owner paths (`pause_policy_as_owner`, `unpause_policy_as_owner`) and must equal the identity's `owner` for `bind_identity`.

> **Design Decision:** `policy.owner` is strictly immutable to guarantee the integrity of the kill switch. Operator rotation is achieved by creating a new policy. This aligns with our Q2 2027 RBAC roadmap.

Rationale: an owner field that anyone can rewrite is a path to take over the pause switch. Because the policy is shared and authorization is field-based, a `set_owner` would turn one compromised operator key into permanent control of the policy. Rotation is therefore a create-and-bind operation: create the new policy with the new owner, bind the identity to it (only while the old policy is not yet holding the identity — binding is one-way per policy), then `revoke` the old policy. The record of the old policy stays on-chain. A named-role model (several operators, role separation, delegated pause) is planned for Q2 2027; until then, custody of the keys is the control (`OPERATIONS.md`).

### 14.8 No event assertions in tests

`sui::test_scenario` exposes no event store to Move unit tests, so the 17 event types are verified by source inspection, not by assertion (§15.3).

---

## 15. Verification Record

### 15.1 Documentation-to-code alignment

| Element | Count | Where documented |
|---|---|---|
| `agent_identity` public functions | 20 (incl. 2 `#[test_only]`) | §1.6–§1.8 |
| `spending_policy` public functions | 37 (incl. 3 `#[test_only]`) | §2.6–§2.11 |
| Private helpers | 6 (`is_valid_metadata`, `validate_and_debit`, `assert_identity_binding`, `pause_internal`, `roll_window`, `record_spend`) | §2.10, §1.8 |
| Structs | 8 (2 caps, registry, identity, policy, `SpendEntry`, proof, 1 mock fixture) | §1.4, §2.4 |
| Events | 16 (5 + 11) | §1.5, §2.5 |
| Constants | 6 (`MAX_METADATA_LEN`, `DAY_MS`, `MAX_RECIPIENTS`, `MAX_PROOF_VALIDITY_MS`, `MAX_SPEND_ENTRIES`, `BUCKET_MS`) | §1.2, §2.2 |
| Abort codes | 24 (6 + 18) | §1.3, §2.3 |

### 15.2 Test suite

| File | Tests | Covers |
|---|---|---|
| `tests/spending_policy_tests.move` | 44 | happy path, sender gate, per-tx and daily limits, zero amount, allowlist (enforcement, empty list, add + dedupe), 24 h boundary, revoke (blocking, irreversibility), pause/unpause (admin and owner), stranger rejected, `set_limits` validation, proof happy path, proof requires binding, proof blocked after identity revocation, expired proof, paused policy issues no proof, identity-aware check after revocation, TRSLSCA-1 validity cap, settlement re-checks (happy path, owner pause, identity revoke, proof from another policy) and the two path-freeze PoCs (uncapped validity, revoked identity), TRSLSCA-2 in-PTB receipt (mint and consume in one PTB), TRSLSCA-3 admin-pause latch, TRSLSCA-4 bound-policy refusal (including the PDF bind → revoke → plain-gate path), TRSLSCA-7 `u128` lifetime total (seeded above `u64::MAX`, and 2^63 x 3 windows), TRSLSCA-8 rolling-window cases, TRSLSCA-9 binding checks (owner mismatch, second identity, revoked identity at binding time), note 2 (a recipient removed after issuance cannot settle), and note 1 (100 spends in 100 minutes, no starvation) |
| `tests/agent_identity_tests.move` | 16 | sequential ids, owner/agent/metadata recorded, zero agent address, empty metadata, metadata rotation, reputation accrual, `record_action` by owner, by agent and by a stranger, governor penalty via cap, penalty floor at zero, revoke idempotence, `assert_active` after revoke, `record_action` after revoke, `update_metadata` after revoke, owner-path revocation rejects a stranger |
| `tests/mock_usdc_tests.move` | 1 | TRSLSCA-10: `init` freezes `CoinMetadata` and `TreasuryCap` (the cap is locked, not burned); supply starts at zero. `mock_usdc` is a test-only module; do not use it in production |
| **Total** | **61** | public API only; no module internals are poked |

### 15.3 Gaps

- Events are not asserted (no event store in `sui::test_scenario`).
- No fuzzing, property-based testing or gas metering; §4 is argued by inspection plus the 61 tests.
- Nothing is exercised against a published package (`0x0`) or real Circle USDC; the currency is the `MOCK_USDC` fixture.
- The `ApprovalProof` settlement flow is tested up to consumption; no test moves real funds.

---

*Document version 5.0 — describes branch `pre-mainnet/hackenproof-notes` (post-audit hardening, not part of tag `v1.0.0-audited`), aligned with the remediated `remediation/hackenproof-2026` branch at its tip (package rename, `check_and_update` and `check_and_update_with_identity` in place of `evaluate_transfer`, the atomic in-PTB `ApprovalProof` receipt with policy/identity re-checks, pause/unpause, `bind_identity`, `remove_recipient`, shared objects and sponsored transactions, Circle settlement model, rolling 24 h ledger with time buckets (note 1), the note 2 allowlist re-check at consume, the note 3 `owner`-immutability decision (§14.7) and the note 4 custody runbook (`OPERATIONS.md`), 61 tests verified with `sui 1.85.2-e36218779b8c`). Supersedes rev. 3.3, which described `truslay_contracts` at commit `2309caf`. Prepared for HackenProof Contract No. 23112026/01.*
