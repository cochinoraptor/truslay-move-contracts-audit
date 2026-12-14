# Business Logic — Truslay Agent Spending Controls

*Plain-language description for non-developers (audit sponsor, legal, operations).*
*Contract reference: HackenProof Contract No. 23112026/01. Package: `agent_firewall`.*

---

## 0. System Boundaries & Sui Integration

**Mandatory reading before §1.** This section defines what is on-chain, what is not, and therefore what this audit covers.

Truslay's architecture is split into two halves: a **local SDK (Layers 1–6)** and an **on-chain Trust Core (Layers 7–8)**.

The local SDK evaluates policies and blocks actions deterministically **without connecting to the Sui blockchain**. Its decision path contains no RPC client: the layer that decides whether an action is permitted is local, synchronous and fail-closed.

The Sui blockchain — and the smart contracts in this repository — is used for:

1. **Layer 7 (Anchor):** immutably recording the local ledger roots.
2. **Layer 8 (Trust Core):** the agent identity registry and the spending policies that gate USDC payments.
3. **Sponsored transactions:** the agent signs each action; Truslay's sponsor account pays the network fee, so the company experiences the flow as gasless.

| Layer / component | Where it runs | Relationship to Sui | Audit scope |
|---|---|---|---|
| Layers 1–6 (policy evaluation, action blocking) | Local SDK, TypeScript/JavaScript | None. No RPC and no blockchain call in the decision path | **Out of scope** |
| Layer 7 — Anchor | Sui, written by the payment/ledger path | Anchors local ledger roots; these modules provide the immutable identity and approval records that path anchors | **In scope — the two modules only** |
| Layer 8 — Trust Core state | Sui (`AgentRegistry`, `AgentIdentity`, `SpendingPolicy<T>` objects) | Identity and spending limits consumed by the payment path | **In scope — the two modules only** |
| USDC settlement (`Coin<USDC>` movement) | Sui, executed by the firewall PTB or by Circle's settlement service | Moves the coin the policy authorized | **Out of scope** (no coin code in this package) |
| Console, API, deployment (Next.js, Cloudflare, Dokploy) | Off-chain infrastructure | Reads chain data; never decides policy | **Out of scope** |

**Therefore, this audit scope is strictly limited to the on-chain logic of `spending_policy.move` and `agent_identity.move`. The local SDK logic is out of scope.**

Four clarifications, so the auditor does not have to ask for them:

- **This repository contains no SDK code.** No TypeScript, JavaScript, Next.js, package manifest, `node_modules/`, build output or deployment configuration — only the Move modules, `sources/mock_usdc.move` (a test-only currency fixture, out of scope). **`mock_usdc` must not be used in production.** Its `CoinMetadata` and `TreasuryCap` are frozen in `init` (the cap is locked, not burned, because `coin::destroy_treasury_cap` is not available in this framework revision), so no one can change the metadata or mint after deployment, the Move manifest, the Move unit tests and Markdown documentation.
- **The modules never touch a coin.** Neither imports `sui::coin`, holds a balance, or splits/joins/transfers USDC. They generate *authorization*; the `Coin<USDC>` movement happens in the settlement path.
- **Where the two halves meet.** The on-chain approval is the record the anchored ledger and the payment path rely on; the local SDK's evaluation is what blocks the action in the local-first flow. Nothing on-chain proves the local decision ran, and no on-chain state is required for it to run.
- **Two authorization paths exist and they are not equivalent.** The atomic gate (`check_and_update`, same transaction as the transfer) is the only on-chain mechanism that makes a payment impossible without authorization. The proof path (`ApprovalProof`) is an atomic in-PTB receipt: it cannot be used in a later transaction. §5 and §7 state the difference plainly.

---

## 1. What the system does, in one paragraph

Truslay lets a company give an AI agent permission to pay for things — API calls, subscriptions, services — without handing the agent a company credit card with no limits. Three on-chain records make that possible: an **agent identity** ("this is the agent, this is who governs it, and it has not been switched off"), a **spending policy** ("this agent may spend up to X per payment and Y per day, and only to these recipients"), and — per payment — either an **atomic check** or an **approval proof**. The company governs the records through a capability it holds; the agent can spend, but cannot change its own limits, payees or identity.

---

## 2. User flow, step by step

### Step 1 — The agent gets an identity

Registration records the company's wallet as the **owner**, the agent's own Sui address as the **agent**, a metadata link (name, capabilities, public-key location), and starts the identity in the **active** state. Registration is permissionless on purpose: creating an identity grants no spending rights, because a policy must be bound to it explicitly in Step 3.

The identity is a **shared object**, so the company can revoke it later even though the agent is the one using it.

### Step 2 — The company defines the spending rules

The company (through its governance capability) creates a policy for the agent and chooses:

- the **maximum per payment** (for example $50),
- the **maximum per day** (for example $500),
- whether the **recipient allowlist** is enforced.

A new policy starts with an **empty list of allowed recipients**, and an empty list means "pay no one". The company must add each payee before a payment can be authorized.

### Step 3 — The company links the policy to the identity

`bind_identity` stores the identity's number in the policy and refuses if the identity belongs to a different agent address, has a different owner, or has been revoked. It also refuses to bind a second, different identity, so binding is one-way: there is no rebind path, and operator tooling must pass the identity object id, not only the agent address. This is what makes revocation meaningful: a fresh active identity cannot be swapped in to bypass a revocation.

### Step 4 — The company adds approved recipients

Each recipient is added by the company's capability. The list is capped at 128 payees, duplicates are ignored, and payees can be **removed** again (`remove_recipient`) — a list can be narrowed, not only grown.

### Step 5 — The agent asks for permission to pay

Two paths, chosen by the integration:

- **Atomic gate.** `check_and_update_with_identity` runs in the *same transaction* as the USDC split and transfer. It checks the caller is the agent, the policy is neither paused nor revoked, the identity is bound and active, the amount is positive and within both limits, and the payee is on the list. If any check fails the whole transaction reverts — the payment cannot happen. The legacy `check_and_update` now refuses to run once the policy is bound to an identity (`EIdentityRequired`), so it cannot skip the kill switch.
- **Approval proof (in-PTB receipt).** `generate_approval_proof` runs the same checks and mints an `ApprovalProof` receipt with a lifetime of at most 5 minutes. The budget is charged at that moment. TRSLSCA-2: the receipt cannot leave the transaction. The same PTB consumes it with `consume_approval_proof`, which takes the policy and the identity and checks that the proof belongs to that policy, the policy is not paused or revoked, and the identity is active. `proof_is_valid` applies the same checks and returns true or false.

### Step 6 — The daily budget rolls

The daily budget does not reset at midnight. Every spend is stored with its time and counts for a full 24 hours. The budget is the sum of the spends inside the last 24 hours, so no group of payments less than 24 hours apart can exceed the daily amount. Spends are grouped into 22.5-minute buckets and each bucket is stamped with its end, so a payment can count for up to 22.5 minutes longer than 24 hours. That is deliberate and safe: it can block a payment, it can never allow one that the exact rule would block. A busy agent that spends more than 64 times a day is not starved by this grouping.

### Step 7 — The company can pause or shut an agent down

Three levels of stop exist, and they are different on purpose:

| Control | Reversible? | Effect |
|---|---|---|
| `pause_policy` / `pause_policy_as_owner` | Yes (`unpause_policy`) | No approval is issued; limits and allowlist are untouched. An owner cannot lift a pause the admin set. |
| `revoke` (policy) | **No** | Zeroes both limits and latches the policy; nothing can restore it. |
| `revoke_agent` / `revoke_agent_as_owner` (identity) | **No** | The identity is marked revoked; every identity-aware approval path aborts. |

Only the admin cap can clear an admin pause; the owner path aborts with `EPausedByAdmin` (19) if it attempts to unpause.

**Important, stated plainly:** the identity kill switch reaches `check_and_update_with_identity`, `generate_approval_proof`, `consume_approval_proof` and `bind_identity`. The legacy `check_and_update` does not take the identity, but it now aborts (`EIdentityRequired`) on any policy that is bound, so a bound policy cannot spend through it. A policy that is never bound to an identity has no identity to revoke; keep unbound policies out of production.

---

## 3. Business rules

| Rule | What it means in practice |
|---|---|
| **Per-payment cap** | No single payment may exceed the amount the company set. A payment exactly equal to the cap is allowed. |
| **Daily budget** | All payments in a rolling 24-hour window must add up to no more than the daily amount. Every payment counts for 24 hours and then stops counting. |
| **Recipient list (whitelist)** | Money can only go to payees the company added; an empty list blocks everything. Payees can be added (idempotently), removed, and the list is capped at 128. |
| **Identity binding** | A policy answers only for the identity bound to it, and only while that identity is active. Binding requires the identity's owner to match the policy owner and its operational address to match the policy's agent. Binding is one-way; there is no rebind path. |
| **Who may spend** | Only the address recorded as `agent` in the policy. The company's capability cannot spend; the agent's address cannot configure. |
| **Ownership** | Configuration requires the module's `AdminCap`; the policy owner may also pause and resume without the cap. The agent, Truslay staff and third parties cannot configure anything. |
| **Revocation** | Both switches are permanent and irreversible on-chain. Records are kept for auditing. |
| **No custody** | The contracts never hold, move or create money. They are the rulebook and the ledger of authorizations. |
| **Amounts** | Whole numbers of the smallest unit of USDC (one USDC = 1,000,000 units). Rounding happens before the request reaches the contract. |
| **Public record** | Registration, revocation, policy creation, allowlist changes, approvals and proof issuance are all public events, readable by anyone. No amounts, balances or payees are secret. |

**Owner immutability:** the policy owner is written when the policy is created and cannot be changed. There is no `set_owner`.

> **Design Decision:** `policy.owner` is strictly immutable to guarantee the integrity of the kill switch. Operator rotation is achieved by creating a new policy. This aligns with our Q2 2027 RBAC roadmap.

The owner holds the pause and resume path (`pause_policy_as_owner`, `unpause_policy_as_owner`) without the admin capability, so an owner field that could be rewritten would be a way to take over the stop switch. To rotate an operator, create a new policy with the new owner, bind the identity to it, and revoke the old policy. The old policy stays on-chain as a record. Named roles and role separation are planned for Q2 2027. Until then, key custody is the control; see [`OPERATIONS.md`](OPERATIONS.md).

**Window type:** the daily budget uses a rolling 24-hour window. Every payment counts for 24 hours from its own timestamp and then stops counting. There is no fixed window and no reset time; the limit is recalculated on every check from the stored payments (TRSLSCA-8 option 2, sliding window). Payments are grouped into 22.5-minute buckets, so the list stays bounded at 64 entries without merging old amounts into a fresher timestamp.

---

## 4. Real-world examples

### Example 1 — A support agent with a small allowance

*Andina Logistics* runs a customer-support agent that may buy SMS credits from two providers.

- Per payment: **$50**. Per day: **$500**. Allowed payees: `sms-provider-a`, `sms-provider-b`.
- The agent buys $12 of credits three times: $36 counted, $464 left for the day.
- At 23:00 the agent tries a $600 purchase: refused, above the $50 per-payment cap.
- At 02:00 it tries another $50: the rolling 24-hour window, not the calendar day, decides whether it fits.

### Example 2 — Procurement agent switched off mid-incident

*Café del Sur* gives a procurement agent a policy of **$200 per payment / $2,000 per day** for two approved suppliers.

At 10:14 the security team sees that the agent's runtime is behaving oddly. The owner pauses the policy (reversible, no reconfiguration needed later), then revokes the agent identity. The identity-aware approval path aborts immediately; the policy is then revoked outright. The records stay on-chain, and the company registers a fresh identity with a new agent address and a new policy.

### Example 3 — Agency paying freelancers

A design studio authorizes an agent to pay three freelancers, **$150 per payment / $900 per day**.

A freelancer leaves the team: the studio **removes** that address from the list, and further payments to it are refused. A new freelancer joins: until the address is added, every attempt to pay them is refused.

---

## 5. How Truslay's SDK and settlement fit in

1. The agent's request (payee, amount) is assembled locally, in Layers 1–6, and evaluated deterministically. A refusal surfaces to the agent immediately, with no network call.
2. If the request passes locally, the firewall submits a **sponsored transaction** signed by the agent:
   - `check_and_update_with_identity` **plus** `coin::split` and the transfer, in one PTB; or
   - `generate_approval_proof` followed by settlement.
3. The outcome — `SpendApproved`, `ApprovalProofIssued`, `ApprovalProofConsumed` — is reported to the console.

From the company's point of view, the console shows which agents exist, which are active, what each policy allows, how much has been spent in the current window, and every payee. The console reads this from the public chain record; it cannot change it.

**Stated plainly:** the contract authorizes and counts; it does not move USDC. On the atomic path the guarantee is same-transaction atomicity. On the proof path the guarantee is that a proof exists only if the controls passed and can be consumed only once. The PTB must pass the policy and identity to `consume_approval_proof`, which refuses a proof from another policy or a revoked identity, refuses a recipient that is no longer on the allowlist, and must still check the proof's amount and recipient before moving funds.

---

## 6. Platform integration: identity, gas, currency and human approval

### 6.1 Identity: the agent's address, not a wallet seed for the company

- The contracts see only addresses and `ctx.sender()`. They do not mention zkLogin, API keys or sessions.
- The company's `owner` address may be a zkLogin-derived address or a multisig; nothing in the package depends on which.
- The **agent's authority is its Sui address**: `policy.agent` must equal the transaction sender. The agent's signing key is therefore a real on-chain credential (unlike the previous design, where the agent held only an off-chain API key hash).
- This version stores **no API-key hash at all**. Off-chain authentication of the agent is the firewall's job. `agent` is immutable, so rotating the agent's address means a new identity and a new policy — by design.

### 6.2 Sponsored transactions: who pays the gas

Sui separates the **sender** (who authorizes; `ctx.sender()` returns this address) from the **gas owner** (who pays the fee in SUI). Because the identity and policy are **shared objects** and authorization is field-based, Truslay can sponsor an agent transaction: the agent signs, Truslay pays, and the policy check is unchanged.

What sponsorship does and does not change:

- It changes **who pays** the fee. Gas is paid in SUI, never counted against the USDC budget.
- It grants **no authority**: a sponsor cannot add a payee, pause, revoke or approve anything, and cannot impersonate `ctx.sender()`.
- It does not relax limits, and it does not replace the agent's signature.

### 6.3 Currency: USDC, six decimals, generic policy

All amounts are `u64` in **USDC base units**; USDC on Sui has six decimals.

| Human amount | Stored value |
|---|---|
| $0.01 | `10_000` |
| $1.00 | `1_000_000` |
| $50.00 | `50_000_000` |
| $500.00 | `500_000_000` |

The policy is generic (`SpendingPolicy<T>`) and does not pin Circle's package id; a policy is instantiated for USDC by the integration:

| Network | Circle USDC type |
|---|---|
| Mainnet | `0xdba34672e30cb065b1f93e3ab55318768fd6fef66c15942c9f7cb846e2f900e7::usdc::USDC` |
| Testnet | `0xa1ec7fc00a6f40db9693ad5d0c193ad3906494428cf252621037bd7117e29::usdc::USDC` |

The contracts perform no decimal scaling, no price conversion and no coin detection: an integrator that passed SUI amounts into a USDC-typed policy would compare incomparable numbers, and the contract could not detect it.

### 6.4 Human-in-the-loop (HITL) and Contract Clause E4

**Neither module has a `requires_human_approval` flag, an approval queue, an approver list, or a per-payment human decision record.** There is no on-chain field a reviewer could call "the human approval". This is unchanged from the previous version, and one thing got worse: because the policy is now shared and the agent's own address submits approvals, the *incidental* human approval of the old design (the principal had to sign every approval) is gone.

| Control | Where it lives | Is it a per-payment human approval? |
|---|---|---|
| Adding/removing a payee | On-chain, admin capability | No — a one-time human authorization of a *payee* |
| Creating or changing the policy limits | On-chain, admin capability | No — an authorization of a *budget* |
| Pausing or revoking | On-chain, admin capability or policy owner | No — an emergency control, not an approval |
| Approving a specific invoice in the console | Off-chain, Truslay backend | Not recorded on-chain; invisible to an auditor of the contracts |

`[TODO: Clarificar con equipo]` Does Clause E4 require a per-payment on-chain approval record, or is an off-chain approval plus an on-chain payee/budget authorization sufficient? If a real HITL mechanism is required, the shape is a `requires_human_approval` flag plus an approver address and a pending-approval object with `approve`/`reject` — none of which exists today.

---

## 7. What this version does not do

Written for the audit sponsor and for operations, so no one assumes a guarantee the code does not provide. Detail: `SPECIFICATION.md` §14 and `AUDIT_FINDINGS_INTERNAL.md`.

| Not provided | Consequence in practice |
|---|---|
| **An unbound policy has no identity** | `check_and_update` fails closed once a policy is bound (`EIdentityRequired`). A policy that is never bound never consults an identity, so bind every production policy and use `check_and_update_with_identity`. |
| **A proof is not a Circle-verified signature** | Sui has no ERC-20 allowance and Circle's USDC exposes no `approve`. The proof is an atomic in-PTB receipt: it is consumed in the same transaction that mints it, and a later transaction cannot use it. |
| **Reputation is self-reported** | Only the identity's owner or its agent may call `record_action`, so no third party can inflate the score. The score is still self-reported and is corrected only by the admin's `penalize`. |
| **No refund for an unused proof** | The budget is charged at issuance; an abandoned or expired proof burns that window capacity. Fail-closed by design. |
| **No key rotation in place** | The agent address is immutable; rotation means a new identity and a new policy. |
| **No on-chain upgrade guarantee** | Whoever holds the `UpgradeCap` can publish a compatible upgrade unless it is burned at publish. Invariants hold for this source version, not automatically for the deployed package. |
| **No per-payment human-approval record** | HITL exists only as payee/budget authorization and off-chain console approvals (§6.4). |

None of this is hidden in the code: every gap above is the absence of a feature or a documented limitation, not a defect in what is implemented. That is why they belong in the audit and in the incident runbook.

---

*Document version 2.9 — describes branch `pre-mainnet/hackenproof-notes` (post-audit hardening, not part of tag `v1.0.0-audited`), aligned with the remediated `remediation/hackenproof-2026` branch at its tip: two authorization paths, the atomic in-PTB `ApprovalProof` receipt with policy/identity re-checks, pause/unpause, `bind_identity`, `remove_recipient`, shared objects and sponsored transactions, Circle USDC settlement, rolling 24 h budget, the note 2 allowlist re-check at consume, time-bucketed ledger (note 1), the owner-immutability decision (note 3), the `AdminCap` custody runbook in `OPERATIONS.md` (note 4), 61 tests verified with `sui 1.85.2`. Supersedes rev. 1.2, which described `truslay_contracts` and `evaluate_transfer`. Prepared for HackenProof Contract No. 23112026/01.*
