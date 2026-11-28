# Technical Specification — Truslay Move Contracts

**Package:** `truslay_contracts`
**Language:** Sui Move (Move 2024)
**Scope of audit:** `sources/agent_identity.move`, `sources/spending_policy.move`
**Contract reference:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo (Truslay, Colombia)
**Baseline commit:** `b1b8496` — *Initial commit: Truslay Move contracts for audit*

---

## 1. Overview

`truslay_contracts` is a two-module Sui Move package that provides the on-chain governance layer for AI agents that spend stablecoins on behalf of a human or corporate principal. The package separates **identity** (who the agent is, and whether it is still allowed to operate) from **spending policy** (how much the agent may move, and to whom). Both are represented as owned objects, so a principal can hold many agents and many policies, and can revoke or restrict any one of them without touching the others.

`agent_identity::Agent` is an owned object created by `register_agent`. It stores the principal address, a hash of the off-chain API key bound to the agent (raw secrets never go on-chain), and a boolean `active` flag. The principal can irreversibly set `active = false` through `revoke_agent`; the object is retained so that historical references and audit trails stay valid. Read-only accessors and a single `assert_active` guard are exposed for other modules that need to enforce the flag.

`spending_policy::SpendingPolicy` is an owned object bound to one `Agent` ID. It holds a per-transaction ceiling, a rolling 24-hour budget, the amount already spent in the current window, the window anchor timestamp, and a whitelist of allowed recipient identifiers. `evaluate_transfer` is the single decision point: it resets the daily window when 24 hours have elapsed, then enforces agent binding, positive amount, non-empty recipient, whitelist membership, per-transaction ceiling and remaining daily budget, in that order. On success it charges the daily counter and emits `TransferApproved`; on any violation it aborts and no state changes. All amounts are unsigned 64-bit integers expressed in USDC base units as defined by the integrating system.

The package is deliberately stateless with respect to funds: it never holds, mints, splits or transfers a `Coin`. It is a policy oracle plus accounting ledger that the integrating transaction is expected to consult before submitting a payment, and it emits events (`AgentRegistered`, `AgentRevoked`, `PolicyCreated`, `RecipientAdded`, `TransferApproved`) that off-chain indexers use to mirror the on-chain state into the Truslay SDK and console.

### 1.1 Purpose — `agent_identity.move`

This module answers one question: *is this agent still allowed to act, and who controls it?* Before it existed, authorization lived entirely off-chain, so a leaked agent key could be used until a human noticed and edited a database row — with no proof of when the key stopped being valid. The module moves that decision on-chain: an `Agent` object records the principal, a fingerprint (hash) of the agent's API key, and an `active` flag that only the principal can turn off. Revocation is a single transaction that anyone can verify, the identity record survives revocation for audit purposes, and the raw API key never touches the chain. Any other module that needs the flag can call `verify_agent` for a boolean or `assert_active` for an abort, so "is the agent alive?" has exactly one on-chain answer instead of one per service.

### 1.2 Purpose — `spending_policy.move`

This module answers the other question: *how much may this agent move, and to whom?* An autonomous agent with a funded wallet is an unbounded liability; the policy turns it into a bounded one by binding a per-transaction ceiling, a rolling 24-hour budget and an explicit allowlist of recipients to a specific agent ID. It solves three problems at once: **loss limitation** (a compromised or hallucinating agent cannot drain the wallet in one transfer), **blast-radius control** (money can only reach payees a human added — and an empty allowlist pays no one, because the check fails closed), and **accounting** (every approval charges the daily counter and emits an event, so the spend visible to the principal matches the spend the policy authorised). The module deliberately holds no funds: it is a decision point plus a ledger that the payment path must consult, not a custodian.

---

## 2. Public Functions

### 2.1 `agent_identity`

#### `register_agent`

```move
public entry fun register_agent(
    owner: address,
    api_key_hash: vector<u8>,
    ctx: &mut TxContext
)
```

| Parameter | Type | Description |
|---|---|---|
| `owner` | `address` | Principal that will own the new `Agent` object. Must equal the transaction sender. |
| `api_key_hash` | `vector<u8>` | Hash of the off-chain API key bound to this agent. Must be non-empty. |
| `ctx` | `&mut TxContext` | Transaction context; supplies the new object UID and the sender. |

- **Returns:** nothing. The `Agent` is transferred to `owner` via `transfer::public_transfer`.
- **Pre-conditions:** `tx_context::sender(ctx) == owner`; `vector::length(api_key_hash) > 0`.
- **Post-conditions:** a new `Agent { owner, api_key_hash, active: true }` exists and is owned by `owner`; `AgentRegistered { agent_id, owner, api_key_hash }` is emitted. No existing state is modified.
- **Aborts:** `E_UNAUTHORIZED (0)` if the sender is not `owner`; `E_INVALID_API_KEY_HASH (2)` if the hash is empty.

#### `revoke_agent`

```move
public entry fun revoke_agent(agent: &mut Agent, ctx: &TxContext)
```

| Parameter | Type | Description |
|---|---|---|
| `agent` | `&mut Agent` | The agent object to deactivate. |
| `ctx` | `&TxContext` | Transaction context; supplies the sender for the authorization check. |

- **Returns:** nothing.
- **Pre-conditions:** the object exists and is owned by the sender; `tx_context::sender(ctx) == agent.owner`.
- **Post-conditions:** `agent.active == false`; `AgentRevoked { agent_id, owner }` is emitted. The object is not destroyed and `owner` and `api_key_hash` are unchanged. The operation is idempotent (revoking twice emits twice and leaves `active == false`).
- **Aborts:** `E_UNAUTHORIZED (0)` if the sender is not the current owner.
- **Note for auditors:** there is no on-chain path to set `active` back to `true`. Reactivation requires registering a new agent and a new policy.

#### `verify_agent`

```move
public fun verify_agent(agent: &Agent): bool
```

- **Parameters:** `agent: &Agent` — the object to inspect.
- **Returns:** `true` iff `agent.active`.
- **Pre-conditions / post-conditions:** none; pure read, no state change, never aborts.

#### `assert_active`

```move
public fun assert_active(agent: &Agent)
```

- **Parameters:** `agent: &Agent` — the object to check.
- **Returns:** nothing.
- **Pre-conditions:** `agent.active == true`.
- **Post-conditions:** none; pure guard for callers that need an abort instead of a boolean.
- **Aborts:** `E_AGENT_INACTIVE (1)` when the agent is revoked.

#### `owner`, `api_key_hash`, `active` (read-only accessors)

```move
public fun owner(agent: &Agent): address
public fun api_key_hash(agent: &Agent): &vector<u8>
public fun active(agent: &Agent): bool
```

- **Parameters:** `agent: &Agent`.
- **Returns:** the stored principal address, a reference to the stored key hash, and the `active` flag respectively.
- **Pre-conditions / post-conditions:** none; pure reads, never abort. `api_key_hash` returns a reference, so callers cannot consume the stored vector.

### 2.2 `spending_policy`

#### `create_policy`

```move
public entry fun create_policy(
    agent_id: ID,
    max_per_tx_usdc: u64,
    daily_budget_usdc: u64,
    clock: &Clock,
    ctx: &mut TxContext
)
```

| Parameter | Type | Description |
|---|---|---|
| `agent_id` | `ID` | On-chain ID of the `Agent` this policy governs. |
| `max_per_tx_usdc` | `u64` | Maximum amount allowed per single transfer, in USDC base units. |
| `daily_budget_usdc` | `u64` | Maximum amount allowed per rolling 24-hour window, in USDC base units. |
| `clock` | `&Clock` | Sui system clock (`0x6`); supplies the initial window anchor. Must be an immutable reference. |
| `ctx` | `&mut TxContext` | Transaction context; the sender becomes the policy `owner`. |

- **Returns:** nothing. The `SpendingPolicy` is transferred to the sender.
- **Pre-conditions:** none enforced by the contract. In particular the contract does **not** verify that `agent_id` refers to an existing `Agent`, and does not reject `max_per_tx_usdc == 0` or `daily_budget_usdc < max_per_tx_usdc`.
- **Post-conditions:** a new `SpendingPolicy` exists with `owner = sender`, `daily_spent_usdc = 0`, `last_reset_timestamp = clock::timestamp_ms(clock)`, an **empty** whitelist (which denies every recipient until entries are added); `PolicyCreated` is emitted.
- **Aborts:** none of its own; only framework aborts (e.g. clock misuse).

#### `add_recipient`

```move
public entry fun add_recipient(
    policy: &mut SpendingPolicy,
    recipient: vector<u8>,
    ctx: &TxContext
)
```

| Parameter | Type | Description |
|---|---|---|
| `policy` | `&mut SpendingPolicy` | The policy to modify. |
| `recipient` | `vector<u8>` | Recipient identifier bytes. The canonical encoding is decided by the integrating system; the contract only compares bytes for equality. |
| `ctx` | `&TxContext` | Transaction context; supplies the sender for the authorization check. |

- **Returns:** nothing.
- **Pre-conditions:** `tx_context::sender(ctx) == policy.owner`; `vector::length(recipient) > 0`.
- **Post-conditions:** if the identifier was not already present it is appended and `RecipientAdded { policy_id, recipient }` is emitted. If it was already present the call is a no-op and emits nothing. The list is bounded only by gas; there is no maximum size.
- **Aborts:** `E_UNAUTHORIZED (0)`; `E_INVALID_RECIPIENT (6)`.

#### `evaluate_transfer`

```move
public entry fun evaluate_transfer(
    policy: &mut SpendingPolicy,
    agent_id: ID,
    recipient: vector<u8>,
    amount_usdc: u64,
    clock: &Clock,
    _ctx: &TxContext
)
```

| Parameter | Type | Description |
|---|---|---|
| `policy` | `&mut SpendingPolicy` | The policy that must authorize the transfer. Charged on success. |
| `agent_id` | `ID` | Agent the transfer is executed for. Must equal `policy.agent_id`. |
| `recipient` | `vector<u8>` | Recipient identifier bytes; must be present in the whitelist. |
| `amount_usdc` | `u64` | Transfer amount in USDC base units; must be `> 0`. |
| `clock` | `&Clock` | Sui system clock; used for the 24-hour window reset. |
| `_ctx` | `&TxContext` | Transaction context. Currently unused by the implementation. |

- **Returns:** nothing. The approval exists only as a state transition plus an event.
- **Pre-conditions:** `agent_id == policy.agent_id`; `amount_usdc > 0`; `vector::length(recipient) > 0`; `recipient` present in `policy.allowed_recipients`.
- **Post-conditions, in implementation order:**
  1. If `clock::timestamp_ms(clock) >= last_reset_timestamp + 86_400_000`, `daily_spent_usdc` is set to `0` and `last_reset_timestamp` to the current time (**lazy reset**: nothing happens while no transfer is evaluated, so an idle policy keeps its anchor until its next call).
  2. `recipient` must be in the whitelist (an empty whitelist denies all — fail-closed).
  3. `amount_usdc <= max_per_tx_usdc`.
  4. `daily_spent_usdc + amount_usdc <= daily_budget_usdc`.
  5. `daily_spent_usdc` is increased by `amount_usdc` and `TransferApproved { policy_id, agent_id, recipient, amount_usdc, daily_spent_usdc, timestamp_ms }` is emitted.
- **Aborts:** `E_AGENT_MISMATCH (1)`, `E_INVALID_AMOUNT (5)`, `E_INVALID_RECIPIENT (6)`, `E_RECIPIENT_NOT_ALLOWED (4)`, `E_MAX_PER_TX_EXCEEDED (2)`, `E_DAILY_BUDGET_EXCEEDED (3)`, `E_ARITHMETIC_OVERFLOW (7)`. Any abort rolls back the daily reset of step 1 in the same transaction.
- **Note for auditors:** the function takes no `&Agent`, so revocation is not consulted on this path; and because it returns nothing and produces no object, the approval is not consumed by (or bound to) any later transfer of funds. Both are documented as open items in §7.

#### `agent_id`, `owner`, `max_per_tx_usdc`, `daily_budget_usdc`, `daily_spent_usdc`, `last_reset_timestamp` (read-only accessors)

```move
public fun agent_id(policy: &SpendingPolicy): ID
public fun owner(policy: &SpendingPolicy): address
public fun max_per_tx_usdc(policy: &SpendingPolicy): u64
public fun daily_budget_usdc(policy: &SpendingPolicy): u64
public fun daily_spent_usdc(policy: &SpendingPolicy): u64
public fun last_reset_timestamp(policy: &SpendingPolicy): u64
```

- **Parameters:** `policy: &SpendingPolicy`.
- **Returns:** the corresponding field.
- **Pre-conditions / post-conditions:** none; pure reads, never abort.

---

## 3. Structures

### `agent_identity::Agent`

```move
public struct Agent has key, store {
    id: UID,
    owner: address,
    api_key_hash: vector<u8>,
    active: bool,
}
```

| Field | Type | Meaning |
|---|---|---|
| `id` | `UID` | Sui object identity. |
| `owner` | `address` | Principal authorized to revoke the agent. |
| `api_key_hash` | `vector<u8>` | Hash of the off-chain API key (never the raw key). |
| `active` | `bool` | `true` while the agent may operate. |

**Abilities:** `key` (it is a Sui object) and `store` (it can be embedded and publicly transferred). No `copy` and no `drop`: the object cannot be duplicated or discarded, and its `active` flag can only change through `revoke_agent`.

### `spending_policy::SpendingPolicy`

```move
public struct SpendingPolicy has key, store {
    id: UID,
    agent_id: ID,
    owner: address,
    max_per_tx_usdc: u64,
    daily_budget_usdc: u64,
    daily_spent_usdc: u64,
    last_reset_timestamp: u64,
    allowed_recipients: vector<vector<u8>>,
}
```

| Field | Type | Meaning |
|---|---|---|
| `id` | `UID` | Sui object identity. |
| `agent_id` | `ID` | ID of the governed `Agent`. |
| `owner` | `address` | Address authorized to add recipients (and, in future versions, to pause or re-limit). |
| `max_per_tx_usdc` | `u64` | Per-transaction ceiling, USDC base units. |
| `daily_budget_usdc` | `u64` | Rolling 24-hour ceiling, USDC base units. |
| `daily_spent_usdc` | `u64` | Amount charged in the current window. |
| `last_reset_timestamp` | `u64` | Window anchor, milliseconds since Unix epoch. |
| `allowed_recipients` | `vector<vector<u8>>` | Whitelist of recipient identifiers; empty denies all. |

**Abilities:** `key`, `store`. No `copy`, no `drop`, so a policy cannot be duplicated (which would clone a budget) or silently discarded. All fields are module-private; they change only through the module's entry functions.

---

## 4. Events

All events have `copy, drop` and are emitted with `sui::event::emit`.

| Event | Module | Fields |
|---|---|---|
| `AgentRegistered` | `agent_identity` | `agent_id: ID`, `owner: address`, `api_key_hash: vector<u8>` |
| `AgentRevoked` | `agent_identity` | `agent_id: ID`, `owner: address` |
| `PolicyCreated` | `spending_policy` | `policy_id: ID`, `agent_id: ID`, `owner: address`, `max_per_tx_usdc: u64`, `daily_budget_usdc: u64` |
| `RecipientAdded` | `spending_policy` | `policy_id: ID`, `recipient: vector<u8>` |
| `TransferApproved` | `spending_policy` | `policy_id: ID`, `agent_id: ID`, `recipient: vector<u8>`, `amount_usdc: u64`, `daily_spent_usdc: u64`, `timestamp_ms: u64` |

There is no event for a whitelist removal or a limit change because no such functions exist in this version (see §7).

---

## 5. Dependencies

Only the Sui framework and the Move standard library are used. No third-party packages, no oracles, no external services.

`agent_identity.move`

| Module | Use |
|---|---|
| `std::vector` | Length check on `api_key_hash`. |
| `sui::event` | `event::emit`. |
| `sui::object` | `object::new`, `object::id`, types `UID`, `ID`. |
| `sui::transfer` | `transfer::public_transfer`. |
| `sui::tx_context` | `tx_context::sender`, `TxContext`. |

`spending_policy.move` — additionally:

| Module | Use |
|---|---|
| `sui::clock` | `clock::timestamp_ms`, type `Clock` (shared system object `0x6`). |
| `std::vector` | Whitelist storage and traversal. |

Resolved package dependency, from `Move.toml`:

```toml
Sui = { git = "https://github.com/MystenLabs/sui.git",
        subdir = "crates/sui-framework/packages/sui-framework",
        rev = "framework/mainnet" }
```

---

## 6. Move Version

| Item | Value |
|---|---|
| Language edition | Move 2024 (`edition = "2024.beta"` in `Move.toml`) |
| Struct/visibility syntax | `public struct`, `public fun` / `public entry fun`, `let mut` (Move 2024) |
| Compiler | `sui move build` / `sui move test` from the Sui CLI |
| Sui framework | `rev = "framework/mainnet"` (tracking branch, not a pinned commit hash) |
| Package address | `truslay_contracts = "0x0"` (unpublished; the actual address is assigned by `sui client publish`) |

**Reproducibility note for the auditor:** the framework dependency is pinned to a branch name, so two builds at different times can resolve different framework commits. Record `sui --version` and the resolved `Move.lock` at build time; pinning `rev` to a commit hash is recommended before any mainnet deployment.

---

## 7. Open Items Observed While Documenting

These are factual observations from writing this specification, listed so the auditor can confirm or reject them independently. They are **not** remediated in this commit and no code change accompanies this document.

1. `evaluate_transfer` does not accept `&Agent` and therefore never consults `Agent.active`; a revoked agent can still obtain policy approval.
2. `evaluate_transfer` returns nothing, so the approval is not bound to the payment that follows it. Amount and recipient are checked at evaluation time only, and the daily counter is charged before (and independently of) any value movement.
3. There is no pause switch: once a policy exists, transfers can only be limited by `add_recipient` (which cannot remove entries) and by the budgets, which cannot be changed after creation.
4. The whitelist has no removal path, and `update_limits` does not exist, so incident response is limited to revoking the agent — which, per item 1, does not block this path either.
5. `assert!(new_spent >= policy.daily_spent_usdc, E_ARITHMETIC_OVERFLOW)` is unreachable: the preceding `+` already aborts with the VM arithmetic error on overflow. The guard is dead code and `E_ARITHMETIC_OVERFLOW (7)` can never surface (see the `arithmetic_overflow_aborts` test, which expects the VM arithmetic error).
6. `create_policy` accepts `agent_id` without checking that the object exists, and accepts zero or inconsistent limits.
7. `MAX_PER_DAY` reset uses `last_reset_timestamp + MS_PER_DAY`, which can overflow only after the year ~584 million; the addition is unchecked but unreachable in practice.

---

## 8. Test Coverage

Unit tests live in `tests/` and use `sui::test_scenario` plus the `#[test_only]` clock helpers. They cover the happy path, both boundary values, every policy abort code that is reachable, and the two identity guards.

| File | Tests |
|---|---|
| `tests/spending_policy_tests.move` | 12 |
| `tests/agent_identity_tests.move` | 6 |
| **Total** | **18** |

Run with:

```bash
sui move test
```

---

*Document version 1.0 — prepared for HackenProof Contract No. 23112026/01.*
