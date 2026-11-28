# Technical Specification — Truslay Move Contracts

**Package:** `truslay_contracts`
**Language:** Sui Move (Move 2024, `edition = "2024.beta"`)
**Modules:** `sources/agent_identity.move` (105 lines), `sources/spending_policy.move` (211 lines)
**Contract reference:** HackenProof Contract No. 23112026/01
**Client:** Luis Guillermo Sanchez Jaramillo (Truslay, Colombia)
**Auditor:** hProof OÜ (Estonia), rep. Dmytro Matviiv
**Baseline commit:** `b1b8496` — *Initial commit: Truslay Move contracts for audit*

---

## 0. System Overview

Truslay lets a principal (a person or a company) delegate spending to an autonomous AI agent without handing that agent an unbounded wallet. Two on-chain objects carry the whole model: an **agent identity** ("who is this agent, and may it still act?") and a **spending policy** ("how much may it move per transfer and per day, and to whom?"). Both are owned objects on Sui, so a principal can hold many agents and many policies, and revoke or restrict one without touching the others.

Neither module ever holds, mints, splits or transfers a `Coin`. Together they form a **decision and accounting layer**: the payment path is expected to consult the policy, and the policy records and emits the approval. That separation is central to understanding both modules and to understanding their current limitations (§7).

The two modules do **not** call each other in this version. `spending_policy` stores a 32-byte `ID` that is meant to refer to an `Agent`, and compares it against an `ID` supplied by the caller. It never imports `agent_identity`, never loads an `Agent` object, and therefore never reads the `active` flag. §3 documents this precisely, because it is the single most important structural fact in the package.

**Reading order:** §1 and §2 are per-module references; §3 covers the interaction between the modules; §4–§6 cover dependencies, build and a worked example; §7 lists observations; §8 lists the tests.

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

**Abilities:** `key` (it is a Sui object with a `UID`) and `store` (it can be embedded in other objects and moved with `transfer::public_transfer`). It has **no `copy`** (an agent identity cannot be duplicated, so the `active` flag has exactly one authoritative instance) and **no `drop`** (it cannot be silently discarded, which keeps the audit trail intact — a revoked agent still exists on-chain).

All fields are private to the module. There is no public constructor, no public setter, and no `transfer_to_object`-style embedding path: the only way to obtain an `Agent` is `register_agent`.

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
| `api_key_hash` | `vector<u8>` | The same hash stored in the object, republished so indexers do not need to fetch the object. |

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

There is no event for "reactivation" because no reactivation path exists (§7, item 4).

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

**Notes:** the function is `public entry`, so it is callable both from a programmable transaction block and from other Move modules. Registering twice with the same hash creates two independent agents; the contract does not enforce uniqueness of `api_key_hash`.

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

1. The transaction sender owns the `Agent` object (enforced by Sui's object model).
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
**Notes:** this is the guard a policy module should call before approving a spend. In this version `spending_policy` does **not** call it (§3.2).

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

The module holds no funds and moves no coins. It is a decision point plus a ledger that the payment path is expected to consult (§7, item 2, documents what happens when it is skipped).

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
| `E_ARITHMETIC_OVERFLOW` | `7` | Intended as an overflow guard on `daily_spent_usdc + amount_usdc`. **Unreachable in this version:** the Move `+` operator aborts with the VM arithmetic error before the guard is evaluated (see §2.7 and §7, item 5). |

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

**Abilities:** `key`, `store`. No `copy` — a policy cannot be duplicated, which matters because duplicating a policy would clone a budget and therefore multiply the agent's allowance. No `drop` — a policy cannot be silently destroyed, which keeps the audit trail and the accounting history intact.

All fields are private. There is no public constructor apart from `create_policy`, and no public setter for any limit, which is why limits cannot be changed after creation (§7, item 3).

`[TODO: Clarificar con equipo]` The canonical encoding of an `allowed_recipients` entry is explicitly left to the integrator ("canonical encoding decided by the integrator" in the source comments). The contract compares bytes only. If the off-chain system ever changes encoding (hex string vs. raw 20/32 bytes vs. a payment-rail account ID), previously added entries silently stop matching. This should be fixed by the team before mainnet.

`[TODO: Clarificar con equipo]` `amount_usdc` is documented as "USDC base units" but the contract has no notion of the coin type, decimals or denomation (it never imports `sui::coin`). Whether "base unit" means 10⁶ per USDC (Sui-native USDC) is an integration assumption, not an on-chain invariant.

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

This is the only event that represents a spend. Nothing in the package binds it to a later coin movement (§7, item 2).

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
| `agent_id` | `ID` | ID of the `Agent` this policy governs. Not validated (§7, item 6). |
| `max_per_tx_usdc` | `u64` | Per-transaction ceiling, USDC base units. |
| `daily_budget_usdc` | `u64` | Daily budget, USDC base units. |
| `clock` | `&Clock` | Sui system clock (`0x6`). Must be an **immutable** reference — Sui refuses to publish entry functions that take `Clock` by value or `&mut`. |
| `ctx` | `&mut TxContext` | The sender becomes the policy `owner`. |

**Returns:** nothing. The policy is transferred to the sender.

**Pre-conditions:** none enforced by the contract. Specifically it does **not** check that `agent_id` refers to an existing `Agent` object, that `max_per_tx_usdc > 0`, or that `daily_budget_usdc >= max_per_tx_usdc`.

**Post-conditions**

1. A new `SpendingPolicy` exists with `owner = sender`, `daily_spent_usdc = 0`, `last_reset_timestamp = clock::timestamp_ms(clock)`, and an empty `allowed_recipients`.
2. `PolicyCreated` is emitted.
3. The policy is transferred to the sender.

**Aborts:** none of its own. Only framework aborts (e.g. invalid clock usage) can occur.

**Notes:** an empty allowlist is fail-closed, so a fresh policy authorises nothing until `add_recipient` is called. This is deliberate: a policy that was created and never configured is inert rather than permissive.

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

**Notes:** the allowlist has no size cap. Every entry is compared by the linear scan in `evaluate_transfer`, so a large allowlist makes every future evaluation more expensive in gas (O(n) per transfer). There is no removal function in this version (§7, item 3), so the list can only grow.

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
| `_ctx` | `&TxContext` | Unused by the implementation. Present for signature symmetry and to allow future sender-based checks. |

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

- It receives **no `&Agent`**, so it cannot read `active`: revocation has no effect on this path (§3.2, §7 item 1).
- It returns nothing, so no later coin transfer must consume anything. Amount and recipient are checked at evaluation time only (§7, item 2).
- The 24-hour reset is **lazy** (no timer, no per-block work), and the whitelist lookup is a linear scan, so evaluation cost grows with the number of allowlisted recipients.

### 2.8 Read-only accessors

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

### 3.2 Functions of `agent_identity` called by `spending_policy`

**None.** `spending_policy.move` does not import `agent_identity`, and no function in it invokes `register_agent`, `revoke_agent`, `verify_agent`, `assert_active`, `owner`, `api_key_hash` or `active`. You can confirm this by inspecting the `use` block at the top of the module: the only imports are `std::vector`, `sui::clock`, `sui::event`, `sui::object`, `sui::transfer` and `sui::tx_context`.

Consequences, stated plainly:

| Intended behaviour | Actual behaviour in this version |
|---|---|
| A revoked agent cannot spend | `evaluate_transfer` never reads `active`, so revocation has no effect on policy approvals |
| The policy verifies the agent exists | `create_policy` stores any `ID`; nothing checks that an `Agent` with that ID exists |
| The policy verifies the calling agent's privacy | The `_ctx` parameter is unused; no sender-based check exists |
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

## 4. Dependencies

Only the Sui framework and the Move standard library. No third-party packages, no oracles, no off-chain services, no administrative keys.

| Module | Used by | What it provides |
|---|---|---|
| `std::vector` | both | `length`, `push_back`, `borrow`, `empty` — allowlist and hash storage. |
| `sui::event` | both | `event::emit`. |
| `sui::object` | both | `object::new`, `object::id`; types `UID`, `ID`. |
| `sui::transfer` | `agent_identity` | `transfer::public_transfer` for the new `Agent`. |
| `sui::tx_context` | both | `tx_context::sender`, type `TxContext`. |
| `sui::clock` | `spending_policy` | `clock::timestamp_ms`, type `Clock` (system object `0x6`). |
| `sui::transfer` | `spending_policy` | `transfer::public_transfer` for the new `SpendingPolicy`. |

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

---

## 5. Move Version and Build

| Item | Value |
|---|---|
| Language edition | Move 2024 (`edition = "2024.beta"`) |
| Syntax used | `public struct`, `public fun` / `public entry fun`, `let mut` |
| Compiler | `sui move build` / `sui move test` from the Sui CLI |
| Sui framework | `rev = "framework/mainnet"` — a **branch**, not a pinned commit |
| Package address | `0x0` (unpublished) |

```bash
sui --version          # record this in the audit report
sui move build
sui move test
```

**Reproducibility caveat:** the framework dependency tracks a branch, so two builds at different dates can resolve different framework commits. Before mainnet, pin `rev` to a commit hash and commit the generated `Move.lock`. Neither is done in this repository (§7, item 7).

---

## 6. Worked Example

A complete onboarding and payment flow, written as a programmable transaction block (PTB) sketch. Names prefixed `$` are PTB results.

```move
// Transaction 1 — principal registers the agent.
// api_key_hash is computed off-chain (hash of the raw API key).
agent_identity::register_agent(
    @0xPRINCIPAL,                    // owner == sender
    $api_key_hash,                   // vector<u8>, non-empty
);

// Transaction 2 — principal creates the policy for that agent.
// $agent_id comes from the AgentRegistered event (or object::id of the new Agent).
spending_policy::create_policy(
    $agent_id,                       // ID
    50_000_000,                      // max per tx: 50 USDC at 6 decimals
    500_000_000,                     // daily budget: 500 USDC at 6 decimals
    @0x6,                            // Clock, immutable reference
);

// Transaction 3 — principal whitelists a payee.
spending_policy::add_recipient(
    $policy,                         // &mut SpendingPolicy
    $payee_bytes,                    // canonical encoding decided off-chain
);

// Transaction 4 — the agent's payment path asks for approval.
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

The gap between transactions 4 and 5 is the reason the package is described as a decision layer rather than an enforcement layer (§7, item 2).

---

## 7. Open Items Observed While Documenting

Factual observations from writing this specification, **not** remediated in this commit. Listed so the auditor can confirm or reject them rather than rediscover them.

1. **Revocation is not consulted.** `evaluate_transfer` takes no `&Agent` and never reads `active`; `assert_active` has no caller. A revoked agent still obtains approvals.
2. **Approval is not bound to payment.** No object, capability or hot potato ties the approved `(recipient, amount)` to the coin movement that follows; a payment path that skips the policy is not blocked on-chain.
3. **No incident-response surface.** No `pause`/`unpause`, `update_limits` or `remove_recipient`; limits are fixed at creation and recipients can only be appended.
4. **No reactivation path.** `revoke_agent` is irreversible.
5. **Dead overflow guard.** The `+` aborts with the VM arithmetic error before `assert!(new_spent >= ...)` runs, so `E_ARITHMETIC_OVERFLOW (7)` can never surface (the `arithmetic_overflow_aborts` test asserts the VM error).
6. **`create_policy` validates nothing.** It accepts any `ID` and any limits, including `max_per_tx_usdc == 0` or `daily_budget_usdc < max_per_tx_usdc`.
7. **Framework revision not pinned.** `rev = "framework/mainnet"` is a branch; no `Move.lock`, no `Published.toml`.
8. **`MS_PER_DAY` addition unchecked.** `last_reset_timestamp + MS_PER_DAY` overflows only after ~584 million years — unreachable, but unchecked.

---

## 8. Test Coverage

Unit tests live in `tests/` and use `sui::test_scenario` plus the `#[test_only]` clock helpers (`clock::create_for_testing`, `set_for_testing`, `destroy_for_testing`). They exercise the public API only; no module internals are poked.

| File | Tests | What is covered |
|---|---|---|
| `tests/spending_policy_tests.move` | 12 | happy path; both limits at their exact boundary; per-tx exceeded; daily budget exceeded on a second transfer; 24 h reset; recipient not whitelisted; empty recipient; zero amount; foreign `agent_id`; `add_recipient` by non-owner; `u64` overflow; and one test that documents the current revocation gap |
| `tests/agent_identity_tests.move` | 6 | registration (owner, hash, active); foreign owner rejected; empty hash rejected; revocation deactivates; revocation by non-owner rejected; `assert_active` aborts for a revoked agent |

```bash
sui move test
```

**Execution status:** authored against the documented Sui framework API but **not compiled or executed** — the delivery environment has no Sui CLI. Run `sui move build` and `sui move test` first; a failure there most likely means a framework-API mismatch in the tests, not in the contracts, which are delivered as audited.

---

*Document version 2.0 — restructured per §1–§8 of the delivery brief: H2 per contract, H3 per function, constants, inter-contract interaction, worked example. Prepared for HackenProof Contract No. 23112026/01.*
