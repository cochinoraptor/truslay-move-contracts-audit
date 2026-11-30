# Technical Specification — Truslay Move Contracts

**Package:** `truslay_contracts`
**Language:** Sui Move (Move 2024, `edition = "2024.beta"`)
**Modules:** `sources/agent_identity.move` (105 lines), `sources/spending_policy.move` (211 lines)
**Contract reference:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo (Truslay, Colombia)
**Auditor:** hProof OÜ (Estonia), rep. Dmytro Matviiv
**Frozen commit:** `2309cafb6bea3fcad04b123d72f774f95e216ad5` — the delivery state for code and docs. Both modules are unchanged since their introduction in `b1b8496` (*Initial commit: Truslay Move contracts for audit*), so their bytes are identical at both commits.

---

## 0. System Overview

Truslay lets a principal (a person or a company) delegate spending to an autonomous AI agent without handing that agent an unbounded wallet. Two on-chain objects carry the whole model: an **agent identity** ("who is this agent, and may it still act?") and a **spending policy** ("how much may it move per transfer and per day, and to whom?"). Both are owned objects on Sui, so a principal can hold many agents and many policies, and revoke or restrict one without touching the others.

Neither module ever holds, mints, splits or transfers a `Coin`. Together they form a **decision and accounting layer**: the payment path is expected to consult the policy, and the policy records and emits the approval. That separation is central to understanding both modules and to understanding their current limitations (§12).

The two modules do **not** call each other in this version. `spending_policy` stores a 32-byte `ID` that is meant to refer to an `Agent`, and compares it against an `ID` supplied by the caller. It never imports `agent_identity`, never loads an `Agent` object, and therefore never reads the `active` flag. §3 documents this precisely, because it is the single most important structural fact in the package.

**Audit scope.** This document describes the two modules in `sources/` and nothing else. Truslay's local SDK (Layers 1–6) evaluates policies deterministically without contacting Sui and is explicitly out of scope; the full boundary statement is in `BUSINESS_LOGIC.md` §0. No SDK function, service or configuration is documented here, and none is required to understand the modules.

**Reading order:** §1 and §2 are per-module references; §3 covers the interaction; §4–§8 cover invariants, authorization, capabilities, cost and upgradeability; §9–§11 cover dependencies, build and a worked example; §12 lists observations; §13 records verification and tests.

---

## 1. `agent_identity.move`

### 1.1 Purpose

This module answers one question: *is this agent still allowed to act, and who controls it?* Without it, authorization lives entirely off-chain — a leaked agent key remains usable until a human notices and edits a database row, and no third party can prove when, or whether, the key was disabled. The module moves that decision on-chain: an `Agent` object records the principal address, a fingerprint (hash) of the agent's API key, and an `active` flag that only the principal can turn off. Revocation is a single transaction that anyone can verify, the identity record survives revocation for audit purposes, and the raw API key never touches the chain. Other modules can query the flag through `verify_agent` (boolean) or `assert_active` (abort).

The module is intentionally minimal: no balances, no allowlists, no time logic. Its only mutable state is the `active` flag, and the only transition is `true → false`.

### 1.2 Constants

| Constant | Value | Purpose |
|---|---|---|
| `E_UNAUTHORIZED` | `0` | Abort code when the transaction sender is not the `owner` of the object being modified. Used by both `register_agent` (sender must equal the `owner` argument) and `revoke_agent` (sender must equal the stored `agent.owner`). |
| `E_AGENT_INACTIVE` | `1` | Abort code returned by `assert_active` when `agent.active == false`. This is the code a caller will see when it tries to act on behalf of a revoked agent and uses the guard function. |
| `E_INVALID_API_KEY_HASH` | `2` | Abort code when `register_agent` receives an empty `api_key_hash`. Empty hashes are rejected because an empty vector is indistinguishable from "no key bound". |

Note that codes are module-local: `E_UNAUTHORIZED` is `0` in **both** modules but refers to different authorization rules. Abort messages must therefore always be interpreted together with the failing module address.

### 1.3 Structures

#### `Agent`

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
| `id` | `UID` | Sui object identity. Read externally with `object::id(&agent)`. |
| `owner` | `address` | Principal authorized to revoke the agent. Set once at registration and never modified afterwards. |
| `api_key_hash` | `vector<u8>` | Hash of the off-chain API key bound to this agent. The hashing function is not constrained by the contract — see the TODO below. |
| `active` | `bool` | `true` while the agent may operate; `false` after `revoke_agent`. |

**Abilities:** `key` (it is a Sui object with a `UID`) and `store` (it can be embedded in other objects and moved with `transfer::public_transfer`). It has **no `copy`** (an agent identity cannot be duplicated, so the `active` flag has exactly one authoritative instance) and **no `drop`** (it cannot be silently discarded, which keeps the audit trail intact — a revoked agent still exists on-chain). The `store` ability is analysed in §6 and §8.

All fields are private to the module. There is no public constructor, no public setter, and no `transfer_to_object`-style embedding path: the only way to obtain an `Agent` is `register_agent`. The module has no `init` function and no one-time witness (§6.3).

`[TODO: Clarificar con equipo]` The contract does not specify which hash function or encoding `api_key_hash` uses (SHA-256? Keccak? hex or raw bytes?). Off-chain components must agree; a mismatch would only affect verifiability of the key binding, not the policy checks.

### 1.4 Events

All events are declared `has copy, drop` and emitted with `sui::event::emit`.

#### `AgentRegistered`

```move
public struct AgentRegistered has copy, drop {
    agent_id: ID,
    owner: address,
    api_key_hash: vector<u8>,
}
```

| Field | Type | Meaning |
|---|---|---|
| `agent_id` | `ID` | ID of the newly created `Agent`. This is the value an integrator must pass as `agent_id` when creating a `SpendingPolicy`. |
| `owner` | `address` | Principal that owns the new agent. |
| `api_key_hash` | `vector<u8>` | The same hash stored in the object, republished so indexers do not need to fetch the object. Note that this puts the fingerprint in permanent, cheap-to-scan public event history. |

#### `AgentRevoked`

```move
public struct AgentRevoked has copy, drop {
    agent_id: ID,
    owner: address,
}
```

| Field | Type | Meaning |
|---|---|---|
| `agent_id` | `ID` | ID of the revoked `Agent`. |
| `owner` | `address` | Current owner (the sender that performed the revocation). |

There is no event for "reactivation" because no reactivation path exists (§12, item 4).

### 1.5 `register_agent`

```move
public entry fun register_agent(
    owner: address,
    api_key_hash: vector<u8>,
    ctx: &mut TxContext
)
```

**Parameters**

| Name | Type | Description |
|---|---|---|
| `owner` | `address` | Principal that will own the new `Agent`. Must equal `tx_context::sender(ctx)`. |
| `api_key_hash` | `vector<u8>` | Non-empty hash of the agent's off-chain API key. |
| `ctx` | `&mut TxContext` | Supplies the new object's `UID` and the transaction sender. |

**Returns:** nothing. The object is transferred to `owner` with `transfer::public_transfer`.

**Pre-conditions**

1. `tx_context::sender(ctx) == owner`.
2. `vector::length(&api_key_hash) > 0`.

**Post-conditions**

1. A new `Agent { owner, api_key_hash, active: true }` exists and is owned by `owner`.
2. `AgentRegistered { agent_id, owner, api_key_hash }` is emitted, where `agent_id = object::id(&agent)`.
3. No other object is read or written.

**Aborts:** `E_UNAUTHORIZED (0)` if the sender is not `owner`; `E_INVALID_API_KEY_HASH (2)` if the hash is empty.

**Notes:** the function is `public entry`, so it is callable both from a programmable transaction block and from other Move modules. Registering twice with the same hash creates two independent agents; the contract does not enforce uniqueness of `api_key_hash` (§12, item 9).

### 1.6 `revoke_agent`

```move
public entry fun revoke_agent(agent: &mut Agent, ctx: &TxContext)
```

**Parameters**

| Name | Type | Description |
|---|---|---|
| `agent` | `&mut Agent` | The object to deactivate. Must be owned by the sender. |
| `ctx` | `&TxContext` | Supplies the sender for the authorization check. |

**Returns:** nothing.

**Pre-conditions**

1. The transaction sender owns the `Agent` object (enforced by Sui's object model, §5).
2. `tx_context::sender(ctx) == agent.owner`.

**Post-conditions**

1. `agent.active == false`.
2. `AgentRevoked { agent_id, owner }` is emitted.
3. `owner` and `api_key_hash` are unchanged; the object is not destroyed or transferred.

**Aborts:** `E_UNAUTHORIZED (0)` if the sender is not `agent.owner`.

**Notes:** the function is idempotent in effect — calling it twice leaves `active == false` and emits `AgentRevoked` twice. It is irreversible: no code path sets `active` back to `true`.

### 1.7 `verify_agent`

```move
public fun verify_agent(agent: &Agent): bool
```

**Parameters:** `agent: &Agent` — the object to inspect.
**Returns:** `agent.active`.
**Pre-conditions / post-conditions:** none. Pure read; cannot abort, cannot change state.
**Notes:** this is the function another module should call if it wants to branch on the flag rather than abort.

### 1.8 `assert_active`

```move
public fun assert_active(agent: &Agent)
```

**Parameters:** `agent: &Agent` — the object to check.
**Returns:** nothing.
**Pre-conditions:** `agent.active == true`.
**Post-conditions:** none. Pure guard.
**Aborts:** `E_AGENT_INACTIVE (1)` if the agent is revoked.
**Notes:** this is the guard a policy module should call before approving a spend. In this version `spending_policy` does **not** call it (§3.2). The function has no caller anywhere in the package.

### 1.9 Read-only accessors

```move
public fun owner(agent: &Agent): address
public fun api_key_hash(agent: &Agent): &vector<u8>
public fun active(agent: &Agent): bool
```

| Function | Returns | Notes |
|---|---|---|
| `owner` | `address` | The principal that can revoke. |
| `api_key_hash` | `&vector<u8>` | A reference, so callers cannot consume the stored vector. |
| `active` | `bool` | Identical to `verify_agent`; `active` is the field-style name, `verify_agent` the predicate-style name. |

All three are pure reads: they cannot abort and cannot mutate.

---

## 2. `spending_policy.move`

### 2.1 Purpose

This module answers the other question: *how much may this agent move, and to whom?* An autonomous agent with a funded wallet is an unbounded liability. A `SpendingPolicy` turns it into a bounded one by binding three limits to an agent ID: a per-transaction ceiling, a rolling 24-hour budget and an explicit allowlist of recipients. It solves three problems at once:

- **Loss limitation** — a compromised or hallucinating agent cannot drain the wallet in a single transfer, and cannot exceed the daily budget across many transfers.
- **Blast-radius control** — money can only reach payees a human added. An empty allowlist pays no one, because the check fails closed.
- **Accounting** — every approval charges the daily counter and emits an event, so what the principal sees matches what the policy authorised.

The module holds no funds and moves no coins. It is a decision point plus a ledger that the payment path is expected to consult (§12, item 2, documents what happens when it is skipped).

### 2.2 Constants

| Constant | Value | Purpose |
|---|---|---|
| `MS_PER_DAY` | `86_400_000` | Length of the budget window in milliseconds. Used in `reset_daily_if_needed`: the daily counter resets when `now >= last_reset_timestamp + MS_PER_DAY`. |
| `E_UNAUTHORIZED` | `0` | Sender is not `policy.owner`. Raised by `add_recipient` (and by any future admin function). |
| `E_AGENT_MISMATCH` | `1` | `agent_id` argument does not equal `policy.agent_id`. Prevents a policy from authorising a different agent. |
| `E_MAX_PER_TX_EXCEEDED` | `2` | `amount_usdc > max_per_tx_usdc`. |
| `E_DAILY_BUDGET_EXCEEDED` | `3` | `daily_spent_usdc + amount_usdc > daily_budget_usdc` after the window reset. |
| `E_RECIPIENT_NOT_ALLOWED` | `4` | Recipient is not in `allowed_recipients`. This is also the code returned when the allowlist is empty, because an empty list contains no recipient (fail-closed). |
| `E_INVALID_AMOUNT` | `5` | `amount_usdc == 0`. Zero-value transfers are rejected so that a "successful" evaluation always corresponds to a real charge. |
| `E_INVALID_RECIPIENT` | `6` | `vector::length(&recipient) == 0` in either `add_recipient` or `evaluate_transfer`. |
| `E_ARITHMETIC_OVERFLOW` | `7` | Intended as an overflow guard on `daily_spent_usdc + amount_usdc`. **Unreachable in this version:** the Move `+` operator aborts with the VM arithmetic error before the guard is evaluated (see §2.7 and §12, item 5). |

### 2.3 Structures

#### `SpendingPolicy`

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
| `agent_id` | `ID` | ID of the `Agent` object this policy governs. Stored as a bare `ID`; the `Agent` object itself is **not** referenced or held. |
| `owner` | `address` | Address authorised to add recipients. Set to the `create_policy` sender. |
| `max_per_tx_usdc` | `u64` | Per-transaction ceiling, in USDC base units. |
| `daily_budget_usdc` | `u64` | Rolling 24-hour ceiling, in USDC base units. |
| `daily_spent_usdc` | `u64` | Amount charged in the current window. Only `evaluate_transfer` writes it. |
| `last_reset_timestamp` | `u64` | Window anchor, milliseconds since the Unix epoch, as reported by the Sui `Clock`. |
| `allowed_recipients` | `vector<vector<u8>>` | Allowlist of recipient identifiers. Each entry is an opaque byte string. Empty list = deny all. |

**Abilities:** `key`, `store`. No `copy` — a policy cannot be duplicated, which matters because duplicating a policy would clone a budget and therefore multiply the agent's allowance. No `drop` — a policy cannot be silently destroyed, which keeps the audit trail and the accounting history intact. Consequences of `store` for wrapping, transferability and upgradeability are in §6 and §8.

All fields are private. There is no public constructor apart from `create_policy`, and no public setter for any limit, which is why limits cannot be changed after creation (§12, item 3).

`[TODO: Clarificar con equipo]` The canonical encoding of an `allowed_recipients` entry is explicitly left to the integrator ("canonical encoding decided by the integrator" in the source comments). The contract compares bytes only, with no normalisation and no length validation. If the off-chain system ever changes encoding (hex string vs. raw 20/32 bytes vs. a payment-rail account ID), previously added entries silently stop matching — and a differently-encoded form of the *same* payee is treated as a different payee.

`[TODO: Clarificar con equipo]` `amount_usdc` is documented as "USDC base units" but the contract has no notion of the coin type, decimals or denomination (it never imports `sui::coin`). Whether "base unit" means 10⁶ per USDC (Sui-native USDC) is an integration assumption, not an on-chain invariant.

### 2.4 Events

All events are `has copy, drop`.

#### `PolicyCreated`

```move
public struct PolicyCreated has copy, drop {
    policy_id: ID,
    agent_id: ID,
    owner: address,
    max_per_tx_usdc: u64,
    daily_budget_usdc: u64,
}
```

| Field | Meaning |
|---|---|
| `policy_id` | ID of the new `SpendingPolicy`. |
| `agent_id` | Agent the policy is bound to (as supplied by the caller; not validated against a real `Agent`). |
| `owner` | Sender of `create_policy`. |
| `max_per_tx_usdc` | Per-transaction ceiling at creation. |
| `daily_budget_usdc` | Daily budget at creation. |

#### `RecipientAdded`

```move
public struct RecipientAdded has copy, drop {
    policy_id: ID,
    recipient: vector<u8>,
}
```

| Field | Meaning |
|---|---|
| `policy_id` | Policy whose allowlist changed. |
| `recipient` | The identifier appended to the allowlist. |

Emitted only when the entry is actually new; a duplicate `add_recipient` call emits nothing.

#### `TransferApproved`

```move
public struct TransferApproved has copy, drop {
    policy_id: ID,
    agent_id: ID,
    recipient: vector<u8>,
    amount_usdc: u64,
    daily_spent_usdc: u64,
    timestamp_ms: u64,
}
```

| Field | Meaning |
|---|---|
| `policy_id` | Policy that approved. |
| `agent_id` | Agent the approval is attributed to. |
| `recipient` | Approved recipient identifier. |
| `amount_usdc` | Approved amount. |
| `daily_spent_usdc` | Counter **after** the charge (includes this transfer). |
| `timestamp_ms` | `clock::timestamp_ms(clock)` at evaluation time. |

This is the only event that represents a spend. Nothing in the package binds it to a later coin movement (§12, item 2).

There is no `RecipientRemoved`, `LimitsUpdated` or `PolicyPaused` event because those functions do not exist in this version.

### 2.5 `create_policy`

```move
public entry fun create_policy(
    agent_id: ID,
    max_per_tx_usdc: u64,
    daily_budget_usdc: u64,
    clock: &Clock,
    ctx: &mut TxContext
)
```

**Parameters**

| Name | Type | Description |
|---|---|---|
| `agent_id` | `ID` | ID of the `Agent` this policy governs. Not validated (§12, item 6). |
| `max_per_tx_usdc` | `u64` | Per-transaction ceiling, USDC base units. |
| `daily_budget_usdc` | `u64` | Daily budget, USDC base units. |
| `clock` | `&Clock` | Sui system clock (`0x6`, shared immutable object). `&Clock` is the only usable form: the framework provides no mutable or consumable handle to it. |
| `ctx` | `&mut TxContext` | The sender becomes the policy `owner`. |

**Returns:** nothing. The policy is transferred to the sender.

**Pre-conditions:** none enforced by the contract. Specifically it does **not** check that `agent_id` refers to an existing `Agent` object, that `max_per_tx_usdc > 0`, or that `daily_budget_usdc >= max_per_tx_usdc`.

**Post-conditions**

1. A new `SpendingPolicy` exists with `owner = sender`, `daily_spent_usdc = 0`, `last_reset_timestamp = clock::timestamp_ms(clock)`, and an empty `allowed_recipients`.
2. `PolicyCreated` is emitted.
3. The policy is transferred to the sender.

**Aborts:** none of its own. Only framework aborts (e.g. invalid clock usage) can occur.

**Notes:** an empty allowlist is fail-closed, so a fresh policy authorises nothing until `add_recipient` is called. This is deliberate: a policy that was created and never configured is inert rather than permissive. Because nothing prevents `max_per_tx_usdc == 0` or `daily_budget_usdc < max_per_tx_usdc`, a misconfigured policy can also be inert or effectively budget-capped (§12, item 6).

### 2.6 `add_recipient`

```move
public entry fun add_recipient(
    policy: &mut SpendingPolicy,
    recipient: vector<u8>,
    ctx: &TxContext
)
```

**Parameters**

| Name | Type | Description |
|---|---|---|
| `policy` | `&mut SpendingPolicy` | Policy to modify. |
| `recipient` | `vector<u8>` | Recipient identifier. Must be non-empty. Encoding is integrator-defined ([TODO] in §2.3). |
| `ctx` | `&TxContext` | Supplies the sender for the authorization check. |

**Returns:** nothing.

**Pre-conditions**

1. `tx_context::sender(ctx) == policy.owner`.
2. `vector::length(&recipient) > 0`.

**Post-conditions**

1. If `recipient` was not present, it is appended to `allowed_recipients` and `RecipientAdded` is emitted.
2. If it was already present, state and events are unchanged (idempotent).
3. No limit or counter is touched.

**Aborts:** `E_UNAUTHORIZED (0)`; `E_INVALID_RECIPIENT (6)`.

**Notes:** the allowlist has no size cap. Every entry is compared by the linear scan in `evaluate_transfer`, so a large allowlist makes every future evaluation more expensive in gas (O(n) per transfer, §7). There is no removal function in this version (§12, item 3), so the list can only grow.

### 2.7 `evaluate_transfer`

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

**Parameters**

| Name | Type | Description |
|---|---|---|
| `policy` | `&mut SpendingPolicy` | Policy that must authorise the transfer. Its daily counter is charged on success. |
| `agent_id` | `ID` | Agent the transfer is executed for. Must equal `policy.agent_id`. |
| `recipient` | `vector<u8>` | Recipient identifier; must be present in the allowlist. |
| `amount_usdc` | `u64` | Amount, USDC base units; must be `> 0`. |
| `clock` | `&Clock` | Sui system clock; used for the 24-hour window reset. |
| `_ctx` | `&TxContext` | Unused by the implementation. Present for signature symmetry only; no sender check is performed. |

**Returns:** nothing. The approval is expressed only as a state change plus an event; no capability, receipt or object is produced.

**Execution order** (this order determines which abort code a caller sees):

```move
// 1. Static binding checks — no state touched.
assert!(agent_id == policy.agent_id, E_AGENT_MISMATCH);      // 1
assert!(amount_usdc > 0, E_INVALID_AMOUNT);                    // 5
assert!(vector::length(&recipient) > 0, E_INVALID_RECIPIENT);  // 6

// 2. Lazy 24h window reset.
let now = clock::timestamp_ms(clock);
reset_daily_if_needed(policy, now);   // now >= last_reset + MS_PER_DAY  =>  spent = 0

// 3. Allowlist (fail-closed: empty list denies everything).
assert!(contains_recipient(&policy.allowed_recipients, &recipient),
        E_RECIPIENT_NOT_ALLOWED);                               // 4

// 4. Per-transaction ceiling.
assert!(amount_usdc <= policy.max_per_tx_usdc, E_MAX_PER_TX_EXCEEDED); // 2

// 5. Daily budget, with an overflow guard that the `+` already makes unreachable.
let new_spent = policy.daily_spent_usdc + amount_usdc;          // aborts on u64 overflow
assert!(new_spent >= policy.daily_spent_usdc, E_ARITHMETIC_OVERFLOW); // 7, dead code
assert!(new_spent <= policy.daily_budget_usdc, E_DAILY_BUDGET_EXCEEDED); // 3

// 6. Charge and record.
policy.daily_spent_usdc = new_spent;
event::emit(TransferApproved { /* ... */ });
```

**Pre-conditions**

1. `agent_id == policy.agent_id`.
2. `amount_usdc > 0`.
3. `vector::length(&recipient) > 0`.
4. `recipient ∈ policy.allowed_recipients`.
5. `amount_usdc <= policy.max_per_tx_usdc`.
6. `policy.daily_spent_usdc + amount_usdc <= policy.daily_budget_usdc` (after the possible reset).

**Post-conditions**

1. If the 24-hour window had elapsed, `daily_spent_usdc` was reset to `0` and `last_reset_timestamp` set to `now` before the checks.
2. `daily_spent_usdc` increased by exactly `amount_usdc`.
3. `TransferApproved` emitted with the post-charge counter.
4. Nothing else in the policy changed.

**Aborts:** `E_AGENT_MISMATCH (1)`, `E_INVALID_AMOUNT (5)`, `E_INVALID_RECIPIENT (6)`, `E_RECIPIENT_NOT_ALLOWED (4)`, `E_MAX_PER_TX_EXCEEDED (2)`, `E_DAILY_BUDGET_EXCEEDED (3)`, or the VM arithmetic error on `u64` overflow. Any abort rolls back the reset of step 2, because a Sui transaction is atomic.

**Notes for the auditor**

- It receives **no `&Agent`**, so it cannot read `active`: revocation has no effect on this path (§3.2, §12 item 1).
- It returns nothing, so no later coin transfer must consume anything. Amount and recipient are checked at evaluation time only (§12, item 2).
- It performs **no sender check**; the only authorization is Sui's object-ownership rule on `policy` (§5, §12 item 10).
- The 24-hour reset is **lazy** (no timer, no per-block work), and the allowlist lookup is a linear scan, so evaluation cost grows with the number of allowlisted recipients (§7).
- The reset sets `last_reset_timestamp = now` rather than advancing it by whole windows, so the window drifts with activity (§12, item 8).

### 2.8 Internal helpers (private)

#### `reset_daily_if_needed`

```move
fun reset_daily_if_needed(policy: &mut SpendingPolicy, now_ms: u64)
```

Not callable from outside the module. If `now_ms >= policy.last_reset_timestamp + MS_PER_DAY`, it sets `daily_spent_usdc = 0` and `last_reset_timestamp = now_ms`; otherwise it does nothing. O(1). Called only from `evaluate_transfer`, and only after the three static assertions, so a rejected transfer cannot reset the window. No event is emitted for a reset.

#### `contains_recipient`

```move
fun contains_recipient(list: &vector<vector<u8>>, recipient: &vector<u8>): bool
```

Linear scan with `while (i < len)`, returning `true` on the first byte-wise equal element. Comparison is exact bytes (`==` on `vector<u8>`), with no normalisation, hashing or length check. Cost is O(n·m) for `n` entries of `m` bytes each (§7). Called from `evaluate_transfer` and `add_recipient` (the latter uses it to deduplicate).

### 2.9 Read-only accessors

```move
public fun agent_id(policy: &SpendingPolicy): ID
public fun owner(policy: &SpendingPolicy): address
public fun max_per_tx_usdc(policy: &SpendingPolicy): u64
public fun daily_budget_usdc(policy: &SpendingPolicy): u64
public fun daily_spent_usdc(policy: &SpendingPolicy): u64
public fun last_reset_timestamp(policy: &SpendingPolicy): u64
```

| Function | Returns |
|---|---|
| `agent_id` | The bound agent `ID`. |
| `owner` | The address allowed to call `add_recipient`. |
| `max_per_tx_usdc` | Current per-transaction ceiling. |
| `daily_budget_usdc` | Current daily budget. |
| `daily_spent_usdc` | Amount charged in the current window. |
| `last_reset_timestamp` | Window anchor in milliseconds. |

All are pure reads. There is no accessor for `allowed_recipients` — an off-chain consumer must rebuild the allowlist from `RecipientAdded` events (and `PolicyCreated` for the empty starting state).

---

## 3. Inter-Contract Interaction

### 3.1 Flow diagram (text)

The diagram below shows what actually happens on-chain in this version. Solid arrows are real calls; dashed arrows are steps performed by the off-chain SDK or by a separate programmable transaction block, not by either module.

```
PRINCIPAL WALLET (onboarding)
════════════════════════════

  [principal wallet]
        │
        │ (1) agent_identity::register_agent(owner, api_key_hash)
        ▼
  ┌──────────────────────────┐
  │  Agent { active: true }  │  owned by principal
  └──────────────────────────┘
        │  agent_id = object::id(&agent)   ← read from AgentRegistered event
        │
        │ (2) spending_policy::create_policy(agent_id, max, budget, clock)
        ▼
  ┌───────────────────────────────────────────────┐
  │ SpendingPolicy { agent_id: <ID>, limits, ... }│  owned by principal
  │ allowed_recipients = []   → pays nobody        │
  └───────────────────────────────────────────────┘
        │
        │ (3) spending_policy::add_recipient(recipient)   × N   [owner only]
        ▼
    allowed_recipients = [r1, r2, ...]

AGENT RUNTIME (per payment)
═══════════════════════════

  [agent key / SDK]
        │
        │ (4) spending_policy::evaluate_transfer(policy, agent_id, r, amount, clock)
        │        │
        │        ├─ agent_id == policy.agent_id ?           (ID comparison only)
        │        ├─ amount > 0 ?
        │        ├─ recipient ∈ allowed_recipients ?
        │        ├─ amount <= max_per_tx ?
        │        └─ daily_spent + amount <= daily_budget ?
        │                 │
        │                 ├── no  ──► abort, nothing changes
        │                 └── yes ──► daily_spent += amount
        │                              emit TransferApproved
        ▼
  [approval recorded]  ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ┐
                                                                  │
  [agent key / SDK]  ─ ─ (5) separate PTB moves the Coin ─ ─ ─ ─ ─┘
                        (not linked to step 4; the policy is not
                         re-checked and the coin is not referenced)

EMERGENCY
═════════

  [principal wallet]
        │
        │ (6) agent_identity::revoke_agent(agent)      → Agent.active = false
        ▼
   no effect on step (4) in this version  ← see §3.2
```

Step (4) also requires the signature of the address that owns the `SpendingPolicy` object, because the object is passed by `&mut` reference (§5). If the policy is owned by the principal, the principal — not the agent's key — must sign that step.

### 3.2 Functions of `agent_identity` called by `spending_policy`

**None.** `spending_policy.move` does not import `agent_identity`, and no function in it invokes `register_agent`, `revoke_agent`, `verify_agent`, `assert_active`, `owner`, `api_key_hash` or `active`. You can confirm this by inspecting the `use` block at the top of the module: the only imports are `std::vector`, `sui::clock`, `sui::event`, `sui::object`, `sui::transfer` and `sui::tx_context`.

Consequences, stated plainly:

| Intended behaviour | Actual behaviour in this version |
|---|---|
| A revoked agent cannot spend | `evaluate_transfer` never reads `active`, so revocation has no effect on policy approvals |
| The policy verifies the agent exists | `create_policy` stores any `ID`; nothing checks that an `Agent` with that ID exists |
| The policy checks who is asking | The `_ctx` parameter is unused; no sender-based check exists (only object ownership matters, §5) |
| The agent's `owner` and the policy's `owner` are related | They are independent addresses; no invariant links them |

The only thing that ties the two modules together is a **value equality on a 32-byte `ID`**: the caller passes `agent_id` to `evaluate_transfer`, and the module compares it with `policy.agent_id`. That comparison proves *"the caller named the same ID that is stored in the policy"*. It does not prove that the agent exists, that it is active, or that the caller is that agent.

This is the "kill-switch is inert" finding. It is a structural gap, not a coding mistake: the guard function `assert_active` exists and is correct, but nothing calls it. Fixing it requires changing `evaluate_transfer` to take `&Agent` (or an `&Agent` handle resolved from `agent_id`), which changes the function signature and therefore the integration contract with the SDK.

`[TODO: Clarificar con equipo]` Is the omission deliberate for this release (policy usable without holding the `Agent` object) or an oversight to be fixed before mainnet? The answer determines whether the fix is a signature change or a separate authorisation layer.

### 3.3 Data shared between the two contracts

There is **no shared object, no shared state, no capability and no dynamic field** between the modules. The only shared datum is an identifier:

| Datum | Where it lives | How it relates |
|---|---|---|
| `agent_id: ID` | `SpendingPolicy.agent_id` (stored copy) and `Agent.id` (as `object::id(&agent)`) | The policy holds a **copy** of the agent's 32-byte object ID. The `Agent` object is not owned by, embedded in, or borrowed by the policy. |
| `owner` | `Agent.owner` and `SpendingPolicy.owner` | Two independent `address` values. In the intended deployment both are the principal's wallet, but no code enforces or checks that. |
| `active` | `Agent.active` only | Never read by `spending_policy`. |
| Limits, allowlist, counters | `SpendingPolicy` only | Never read by `agent_identity`. |

Because the link is a value and not a reference, deleting or transferring the `Agent` does not affect the policy, and a policy can be created before its agent exists or after its agent was revoked. Conversely, because the ID is copied at creation time, a policy can never be "re-pointed" to a different agent; the only way to bind a new agent is to create a new policy.

Dependency direction, for the package graph:

```
agent_identity  ◄── no import ──  spending_policy
      ▲                                  ▲
      │                                  │
      └──────── SDK / PTB ───────────────┘
              (calls both, in order)
```

Neither module depends on the other; both are modules of the same package (`truslay_contracts`), so adding the import later needs no manifest change — only a `use` line and the signature change in §3.2.

---

## 4. State Invariants

These are properties of **every reachable state** of the two objects. They were established by reading the code; the package contains no property-based or fuzz tests, so none has been machine-checked (§13.3).

### 4.1 Invariants that hold

| ID | Invariant | Why it holds |
|---|---|---|
| **INV-1** | `daily_spent_usdc <= daily_budget_usdc` for every live `SpendingPolicy`. | `daily_budget_usdc` is written only in `create_policy` (so it never decreases), `daily_spent_usdc` starts at `0`, a reset writes `0`, and the only other write is guarded by `new_spent <= daily_budget_usdc`. |
| **INV-2** | Every `TransferApproved.amount_usdc <= max_per_tx_usdc` for its policy. | `max_per_tx_usdc` is immutable after creation and the assertion precedes the charge. |
| **INV-3** | `agent_id`, `owner`, `max_per_tx_usdc` and `daily_budget_usdc` never change after `create_policy`; `Agent.owner` and `Agent.api_key_hash` never change after `register_agent`. | No code path writes them. This is a property of the source, not of the deployed package (§8). |
| **INV-4** | `allowed_recipients` is append-only and duplicate-free. | `add_recipient` pushes only when `contains_recipient` returns `false`; no other function mutates the vector, and no removal function exists. |
| **INV-5** | `last_reset_timestamp` is non-decreasing and never ahead of the `Clock` reading of the last evaluation that wrote it. | It is only assigned `now_ms`, which comes from `clock::timestamp_ms`. |
| **INV-6** | A `SpendingPolicy` can be neither copied nor destroyed, so one creation yields exactly one budget. | The struct has `key, store` only; `create_policy` is the sole constructor. |
| **INV-7** | `Agent.active` is monotone: `true → false` only. | `revoke_agent` is the only writer and assigns `false`. |
| **INV-8** | The sum of `TransferApproved.amount_usdc` for one `policy_id` between two resets is `<= daily_budget_usdc`. | Each approval charges the counter before emitting, and INV-1 bounds the counter. |
| **INV-9** | Approval and rejection are atomic with respect to the counter: a failed evaluation leaves `daily_spent_usdc` and `last_reset_timestamp` untouched. | Sui rolls back the whole transaction on abort, including the reset in step 2. |

### 4.2 Invariants that do **not** hold

Each of these is a statement a reviewer might assume, and each is falsified by the code. They are the factual basis of the findings in `AUDIT_FINDINGS_INTERNAL.md`.

| ID | Assumed property | Status | Evidence |
|---|---|---|---|
| **NOINV-1** | A revoked agent cannot obtain an approval. | **False** | `evaluate_transfer` takes no `&Agent` and never reads `active`; test `known_gap_revoked_agent_does_not_block_approval` demonstrates approval after revocation. |
| **NOINV-2** | An approval implies a matching payment. | **False** | No object, capability or hot potato is returned; step (5) of §3.1 is optional and unchecked. |
| **NOINV-3** | `policy.agent_id` refers to an existing, live `Agent`. | **False** | `create_policy` accepts any `ID`, including one never issued (`object::id_from_address(@0xDEAD)` in tests). |
| **NOINV-4** | `daily_spent_usdc` equals USDC actually moved. | **False** | It counts approvals; the module never sees a `Coin`. |
| **NOINV-5** | Only the agent may request approvals. | **False** | No sender check; the effective gate is object ownership, which the principal normally holds (§5). |
| **NOINV-6** | Allowlist entries are addresses. | **False** | Entries are opaque `vector<u8>` of unconstrained length; `add_recipient` validates only non-emptiness. |
| **NOINV-7** | A policy's allowlist can be narrowed. | **False** | Append-only, no removal function. |
| **NOINV-8** | The daily window is a strict rolling 24 hours. | **False** | The window restarts at `now` on the first evaluation after expiry, so two full budgets can be spent minutes apart across a boundary (§12, item 8). |

---

## 5. Access Control Matrix

Authorization in this package comes from two independent layers:

1. **Sui object-ownership rule (implicit, enforced by the runtime).** An entry function that takes an owned object by `&mut` (or by value) requires that object as a transaction input, and a transaction can only use an owned object if it is signed by that object's owner.
2. **Explicit `tx_context::sender` assertions (in code).** Only `add_recipient` and the two `agent_identity` mutators perform one.

The table states both. "Principal" is the address that owns the objects at hand; "Agent key" is the off-chain signing key whose hash is stored in `Agent.api_key_hash` — note that this key **is not** an on-chain principal and has no special rights.

| Function | Object input owner must sign (layer 1) | Explicit sender check (layer 2) | Principal | Agent key | Third party |
|---|---|---|---|---|---|
| `agent_identity::register_agent` | — (creates a new object, which is sent to `owner`) | `sender == owner` argument | Yes | Only as itself | Only as itself |
| `agent_identity::revoke_agent` | `Agent` | `sender == agent.owner` | Yes | No | No |
| `agent_identity::verify_agent` / `assert_active` | — (pure read) | none | Read | Read | Read |
| `agent_identity::owner` / `api_key_hash` / `active` | — (pure read) | none | Read | Read | Read |
| `spending_policy::create_policy` | — (creates a new object, which is sent to the sender) | none | Yes | Only as itself | Only as itself |
| `spending_policy::add_recipient` | `SpendingPolicy` | `sender == policy.owner` | Yes | No | No |
| `spending_policy::evaluate_transfer` | `SpendingPolicy` | **none** | Yes | **No** — unless it owns the policy object (see below) | No |
| `spending_policy` accessors | — (pure read) | none | Read | Read | Read |
| `reset_daily_if_needed`, `contains_recipient` | — (module-private) | n/a | No | No | No |

**The important row is `evaluate_transfer`.** It contains no sender check, but layer 1 still applies: the caller's transaction must be signed by the address that owns the `SpendingPolicy`. In the intended deployment that address is the principal's wallet, so an autonomous agent holding only its own key **cannot** submit the approval itself. Two workarounds exist, neither of them in this package:

- transfer the policy object to the agent's address with `0x2::transfer::public_transfer` (legal because the struct has `store`), which makes `policy.owner` and the object owner diverge and breaks `add_recipient` for the principal; or
- wrap the policy in a shared object that forwards the call (requires new code; `store` makes this possible).

**Roles.** There is no admin, no governance address, no `friend` declaration, no `Publisher` object, no capability and no `init` function. The only privileged address is the `owner` recorded in each object, and only for the functions listed above.

---

## 6. Capability and Hot Potato Model

### 6.1 Current state: neither pattern is used

| Pattern | Definition | Present in this package? |
|---|---|---|
| Capability | A struct with `key` but **no** `store` (and normally no `copy`/`drop`), so it can only live in its own module's transactions and its mere presence in an argument proves authority. | **No.** `Agent` and `SpendingPolicy` both have `key, store`; authority is address-based, not token-based. |
| Hot potato | A struct with **no abilities at all** (`no key, store, copy, drop`), so it can only exist inside one transaction and must be consumed before it ends. | **No.** `evaluate_transfer` returns `()`. |

### 6.2 Consequences, and why `store` matters

- `key` gives each object a `UID` and makes it a Sui object. `store` is what makes `transfer::public_transfer` legal for it, i.e. it lets **any** code move the object without calling this module. Both structs are therefore freely transferable and wrappable.
- Because `SpendingPolicy` is transferable, object ownership and the `owner` field can diverge: whoever now owns the object can call `evaluate_transfer` (layer 1), while only the recorded `owner` can call `add_recipient` (layer 2). Nothing reconciles the two (§12, item 10).
- Because `Agent` is transferable and wrappable, the address that physically holds the identity need not be the address in `owner`. Unwrapping by a third party would also expose `api_key_hash`, which is public data anyway (it is in the event).
- Because there is no hot potato, the approval is only a flag plus an event. Nothing forces the caller to complete the payment in the same transaction, and nothing proves afterwards that the payment matched the approval (NOINV-2).

### 6.3 The recommended pattern (not implemented here)

An approvals-as-capability design would have `evaluate_transfer` return a `TransferReceipt` (or hot potato) carrying `policy_id`, `recipient`, `amount_usdc` and the window anchor, with **no `drop`** and no `store`. The settlement function that moves the `Coin` would take that receipt by value and consume it, so:

- approval and payment become one atomic unit — a payment cannot happen without an approval, and an approval cannot be abandoned while leaving the budget charged;
- the details consumed at settlement are provably the ones that were checked;
- a compensating `cancel` function would be needed for the "approve but abort payment" case, plus an expiry so receipts cannot be replayed.

None of this exists in the delivered version; it is remediation work for after the audit (§12, item 2).

---

## 7. Gas and Complexity Limits

| Property | Finding |
|---|---|
| Loops | Exactly **one** loop in the package: `while (i < len)` in `contains_recipient`. No `for`, no recursion, no `sui::table`, no dynamic fields. |
| Iteration bound | `len = vector::length(&policy.allowed_recipients)`. There is **no on-chain cap**: `add_recipient` accepts entries forever, and no function removes them. |
| Per-evaluation cost | O(n·m) — `n` allowlist entries, each compared byte-wise with the `m`-byte argument. `reset_daily_if_needed` is O(1); the event costs O(m). |
| Cumulative cost of configuration | `add_recipient` scans before appending, so filling a list of `n` entries costs O(n²) overall — paid by the principal, once. |
| Failure mode | A policy whose allowlist grows until `evaluate_transfer` no longer fits in a transaction's gas budget becomes **permanently unusable**, because the list cannot be shrunk or abandoned in place; recovery requires creating a new policy. Griefing is limited to the owner, since only `owner` can add entries, but the risk is real for long-lived policies. |
| Practical guidance | Keep allowlists small (hundreds, not tens of thousands). This is a convention with no on-chain enforcement. The actual ceiling is the transaction gas budget the client sets, itself bounded by the network's maximum gas budget; a client that sets it too low sees the transaction rejected before execution. |
| Worst-case inputs | `recipient` length is unbounded (`add_recipient` checks only `> 0`), so a single large entry raises the per-comparison cost. `allowed_recipients` has no per-entry length limit. |

---

## 8. Upgradeability and Mutability

| Item | Value |
|---|---|
| `published-at` / `original-id` in `Move.toml` | absent — package never published (`truslay_contracts = "0x0"`) |
| Objects referring to `UpgradeCap` | none; the package never imports `sui::package` |
| Code constraining upgrades | none |
| Structs with `store` | both (`Agent`, `SpendingPolicy`) |
| Structs that can be wrapped or embedded | both |
| Default upgrade policy at publish | `compatible` (the Sui CLI default), unless the publisher chooses otherwise while publishing |

**What this means.** On `sui client publish`, the publisher receives an `UpgradeCap` for `truslay_contracts`. Nothing in the package reads, restricts, or timelocks it, so whoever holds that cap can publish a *compatible* upgrade that adds functions and changes function bodies. Compatible upgrades cannot remove or change existing struct layouts, but **they can add code that writes the private fields of existing objects** — the fields are private to the module, and the upgraded module is still that module. Limits that are immutable by construction today (INV-3) are therefore a property of *this source version*, not of the deployed package.

The only on-chain way to make the audited bytecode the permanent behaviour is to publish with the immutable policy (burning the `UpgradeCap`) — after which no fix can be deployed either. Otherwise the cap should be held by a multisig or a timelock, and the chosen policy should be written into the audit report.

`[TODO: Clarificar con equipo]` Who will hold the `UpgradeCap`, and which policy (`compatible`, `additive`, `dependency`, `immutable`) will be used at publish? The answer changes the security model from "audited and frozen" to "audited, with a trusted upgrade authority".

Separately, `store` makes both objects transferable and wrappable by third-party code (§6.2), which is a mutability surface that exists independently of the upgrade policy.

---

## 9. Dependencies

Only the Sui framework and the Move standard library. No third-party packages, no oracles, no off-chain services, no administrative keys.

| Module | Used by | What it provides |
|---|---|---|
| `std::vector` | both | `length`, `push_back`, `borrow`, `empty` — allowlist and hash storage. |
| `sui::event` | both | `event::emit`. |
| `sui::object` | both | `object::new`, `object::id`; types `UID`, `ID`. |
| `sui::transfer` | both | `transfer::public_transfer` for the new `Agent` and the new `SpendingPolicy`. |
| `sui::tx_context` | both | `tx_context::sender`, type `TxContext`. |
| `sui::clock` | `spending_policy` | `clock::timestamp_ms`, type `Clock` (system object `0x6`). |

From `Move.toml`:

```toml
[package]
name = "truslay_contracts"
edition = "2024.beta"

[dependencies]
Sui = { git = "https://github.com/MystenLabs/sui.git",
        subdir = "crates/sui-framework/packages/sui-framework",
        rev = "framework/mainnet" }

[addresses]
truslay_contracts = "0x0"
sui = "0x2"
```

`0x6` (the `Clock`) and `0x2` (the framework) are Sui system addresses and need no configuration. `truslay_contracts = "0x0"` means the package is **not yet published**; the real address is assigned by `sui client publish` and recorded in the generated `Published.toml` (not present in this repository).

The test modules additionally use `sui::test_scenario` and `sui::clock`'s `#[test_only]` helpers; these are available from the same dependency and need no `[dev-dependencies]` entry.

### 9.1 Sui core objects and types the modules interact with

| Sui item | How it appears in the code | Where | Notes |
|---|---|---|---|
| `TxContext` | `&mut TxContext` in constructors, `&TxContext` in mutators | both modules | Source of the transaction `sender` and of new `UID`s. `evaluate_transfer` accepts `_ctx` but never reads it (§12, item 10). |
| `UID` | private field `id` | `Agent.id`, `SpendingPolicy.id` | Created with `object::new(ctx)` and never removed, so both objects live forever. |
| `ID` | copied 32-byte identifier | `SpendingPolicy.agent_id`, event fields | A value, not a reference to the object it names (§3.3). |
| `Clock` (system object `0x6`) | `&Clock` | `create_policy`, `evaluate_transfer` | Shared immutable object; read with `clock::timestamp_ms`. No mutable or consumable handle exists, which is why the parameter can only be `&Clock`. |
| Events | `event::emit` | both modules | Five event structs, all `has copy, drop`. Emitted payloads are public and permanent. |
| `transfer::public_transfer` | function call | both constructors | Legal because both structs carry `store` (§6.2, §8). |
| `Coin<USDC>` | **not referenced** | — | No module imports `sui::coin`. No coin is held, split, joined or transferred: USDC movement belongs to the settlement path outside this package (§12, item 2). |
| `UpgradeCap` | **not referenced** | — | Nothing in the package reads or constrains it (§8). |
| `Table` / dynamic fields | **not used** | — | All state lives in the two structs; the allowlist is a plain `vector` (§7). |

---

## 10. Move Version and Build

| Item | Value |
|---|---|
| Language edition | Move 2024 (`edition = "2024.beta"`) |
| Syntax used | `public struct`, `public fun` / `public entry fun`, `let mut` |
| Compiler | `sui move build` / `sui move test` from the Sui CLI |
| Sui CLI used for verification | `sui 1.84.2-fdbc1e0e2ed8` (official `mainnet-v1.84.2` release binary) |
| Sui framework (declared) | `rev = "framework/mainnet"` — a **branch**, not a pinned commit |
| Sui framework (resolved) | `e83d69069e4023cce4a2dcde2b9c74384418fee1`, pinned in `Move.lock` |
| Lockfile | `Move.lock` committed (pins Sui and MoveStdlib to the commit above) |
| Package address | `0x0` (unpublished) |

```bash
sui --version          # record this in the audit report
sui move build
sui move test
```

**Reproducibility:** the dependency in `Move.toml` still tracks a branch, so a fresh resolution can pick a different framework commit. The resolved commit is now pinned in the committed `Move.lock` (`e83d69069e4023cce4a2dcde2b9c74384418fee1`), so any build that honours the lockfile is reproducible; deleting `Move.lock` or updating the resolver is not. Pinning `rev` to a commit hash in `Move.toml` is still recommended before mainnet (§12, item 7), because the lockfile protects the build but not the next resolution.

**Verification (2026-11-30):** with `sui 1.84.2-fdbc1e0e2ed8`, `sui move build` exits 0 — no errors, seven linter warnings on the frozen source (`WSL01011` redundant `public entry` ×6, `WC04037` deprecated `vector::empty` ×1), none fixed — and `sui move test` reports `Test result: OK. Total tests: 23; passed: 23; failed: 0`. Verbatim output, timings and the test-side changes needed to compile: [`docs/TEST_REPORT.md`](docs/TEST_REPORT.md).

---

## 11. Worked Example

A complete onboarding and payment flow, written as a programmable transaction block (PTB) sketch. Names prefixed `$` are PTB results. Each numbered block is a separate transaction, signed as noted.

```move
// Transaction 1 — principal registers the agent. Signed by the principal.
// api_key_hash is computed off-chain (hash of the raw API key).
agent_identity::register_agent(
    @0xPRINCIPAL,                    // owner == sender
    $api_key_hash,                   // vector<u8>, non-empty
);

// Transaction 2 — principal creates the policy for that agent. Signed by the principal.
// $agent_id comes from the AgentRegistered event (or object::id of the new Agent).
spending_policy::create_policy(
    $agent_id,                       // ID
    50_000_000,                      // max per tx: 50 USDC at 6 decimals
    500_000_000,                     // daily budget: 500 USDC at 6 decimals
    @0x6,                            // Clock, immutable reference
);

// Transaction 3 — principal whitelists a payee. Signed by the principal (owner field).
spending_policy::add_recipient(
    $policy,                         // &mut SpendingPolicy
    $payee_bytes,                    // canonical encoding decided off-chain
);

// Transaction 4 — the payment path asks for approval.
// NOTE: $policy is an owned object, so this transaction must be signed by the
// address that owns it — in the default setup, the principal, not the agent key (§5).
spending_policy::evaluate_transfer(
    $policy,
    $agent_id,                       // must equal policy.agent_id
    $payee_bytes,                    // must be in the allowlist
    12_000_000,                      // 12 USDC
    @0x6,
);
// On success: daily_spent_usdc += 12_000_000 and TransferApproved is emitted.
// On failure: the whole transaction aborts and daily_spent_usdc is unchanged.

// Transaction 5 — the payment itself.
// In this version this is a *separate* step that does not consume anything
// produced by transaction 4. Nothing on-chain requires it to happen, and
// nothing on-chain proves that the amount moved equals the amount approved.
```

The gap between transactions 4 and 5 is the reason the package is described as a decision layer rather than an enforcement layer (§12, item 2), and the signature requirement in transaction 4 is why an agent key alone cannot drive the flow (§5, §12 item 10).

---

## 12. Open Items Observed While Documenting

Factual observations from writing this specification, **not** remediated in this commit. Listed so the auditor can confirm or reject them rather than rediscover them. Element-by-element detail and recommendations are in `AUDIT_FINDINGS_INTERNAL.md`.

1. **Revocation is not consulted.** `evaluate_transfer` takes no `&Agent` and never reads `active`; `assert_active` has no caller. A revoked agent still obtains approvals. (NOINV-1)
2. **Approval is not bound to payment.** No object, capability or hot potato ties the approved `(recipient, amount)` to the coin movement that follows; a payment path that skips the policy is not blocked on-chain. (NOINV-2, §6)
3. **No incident-response surface.** No `pause`/`unpause`, `update_limits` or `remove_recipient`; limits are fixed at creation and recipients can only be appended.
4. **No reactivation path.** `revoke_agent` is irreversible.
5. **Dead overflow guard.** The `+` aborts with the VM arithmetic error before `assert!(new_spent >= ...)` runs, so `E_ARITHMETIC_OVERFLOW (7)` can never surface (the `arithmetic_overflow_aborts` test asserts the VM error).
6. **`create_policy` validates nothing.** It accepts any `ID` and any limits, including `max_per_tx_usdc == 0` or `daily_budget_usdc < max_per_tx_usdc`.
7. **Framework revision not pinned in the manifest.** `rev = "framework/mainnet"` is a branch; `Move.lock` now pins the resolved commit (`e83d6906…fee1`), but the next resolution stays unconstrained, and there is no `Published.toml`.
8. **`MS_PER_DAY` addition unchecked, and the window drifts.** `last_reset_timestamp + MS_PER_DAY` overflows only after ~584 million years — unreachable, but unchecked. The reset assigns `now` instead of advancing by whole windows, so the "rolling" window is really a restart-on-first-use window and two full budgets can be spent minutes apart across a boundary (NOINV-8).
9. **`api_key_hash` is not unique, and it is published in the event.** Two agents may share a fingerprint, and the fingerprint is permanently in public event history.
10. **Caller model is implicit and split.** `evaluate_transfer` has no sender check, while `add_recipient` checks the `owner` field; object ownership (which can be transferred, §8) decides who may evaluate. The agent's own key cannot call the approval in the default setup.
11. **`E_UNAUTHORIZED` is `0` in both modules.** Correct per module, but abort code `0` alone is ambiguous across the package.

---

## 13. Verification Record and Tests

### 13.1 Documentation-to-code alignment

Every element below was re-read in the source and compared with this document. All match; the private helpers were the only gap found in the previous revision and now have their own subsections (§2.8).

| Element | Count | Where documented | Signature / value matches code |
|---|---|---|---|
| `agent_identity` public functions | 7 | §1.5–§1.9 | Yes |
| `spending_policy` public functions | 9 | §2.5–§2.7, §2.9 | Yes |
| Private helpers | 2 | §2.8 | Yes |
| Structs | 2 | §1.3, §2.3 | Yes (fields, order, abilities) |
| Events | 5 | §1.4, §2.4 | Yes (fields, `copy, drop`) |
| Constants | 12 (3 + 9, including `MS_PER_DAY`) | §1.2, §2.2 | Yes (names, values, purpose) |
| Abort conditions | 10 assert sites | §1.5–§1.8, §2.6–§2.7 | Yes (codes and order) |

### 13.2 Test coverage

Unit tests live in `tests/` and use `sui::test_scenario` plus the `#[test_only]` clock helpers (`clock::create_for_testing`, `set_for_testing`, `destroy_for_testing`). They exercise the public API only; no module internals are poked.

| File | Tests | What is covered |
|---|---|---|
| `tests/spending_policy_tests.move` | 12 | happy path; both limits at their exact boundary; per-tx exceeded; daily budget exceeded on a second transfer; 24 h reset; recipient not whitelisted; empty recipient; zero amount; foreign `agent_id`; `add_recipient` by non-owner; `u64` overflow; and one test that documents the current revocation gap |
| `tests/agent_identity_tests.move` | 6 | registration (owner, hash, active); foreign owner rejected; empty hash rejected; revocation deactivates; revocation by non-owner rejected; `assert_active` aborts for a revoked agent |
| `tests/boundary_tests.move` | 5 | empty allowlist denies every recipient; duplicated recipient is ignored; `add_recipient` rejects an empty identifier; the window does not reset one millisecond before 24 h; revocation is idempotent |
| **Total** | **23** | public API only; no module internals are poked |

```bash
sui move test
```

**Execution status (2026-11-30):** compiled and executed with `sui 1.84.2-fdbc1e0e2ed8` — build exit 0, `Test result: OK. Total tests: 23; passed: 23; failed: 0`. The suites as first authored had never been compiled and failed with 25 occurrences of `error[EC06001]: unused value without 'drop'` in `#[expected_failure]` tests, because a deliberate abort leaves the `Scenario`, `Agent`, `SpendingPolicy` and `Clock` values live. The fix stayed inside `tests/`: an unreachable cleanup call after each expected abort (a `cleanup` helper) and `vector[]` in place of the deprecated `vector::empty`. No assertion, abort code or expectation was changed, and `sources/` digests are unchanged. Verbatim output: [`docs/TEST_REPORT.md`](docs/TEST_REPORT.md).

### 13.3 Gaps in this verification

- The tests cover the public API only: `sui::test_scenario` exposes no event store, so the five events are verified by source inspection, not by assertion.
- No property-based, fuzz or gas-metering test exists, so the invariants in §4.1 are argued by inspection plus the 23 unit tests; gas cost and allowlist growth are not measured.
- Nothing here was checked against a published package, because none exists (`0x0`).

---

*Document version 3.3 — unifies the baseline reference on the frozen commit `2309cafb6bea3fcad04b123d72f774f95e216ad5`, kept as the single delivery identifier throughout (3.2 recorded the executed build and test run — Sui 1.84.2, build exit 0, 23/23 tests passing — and the committed `Move.lock` in §10, §13.2 and §12). Prepared for HackenProof Contract No. 23112026/01.*
