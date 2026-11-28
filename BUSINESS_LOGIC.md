# Business Logic — Truslay Agent Spending Controls

*Plain-language description for non-developers (audit sponsor, legal, operations).*
*Contract reference: HackenProof Contract No. 23112026/01.*

---

## 0. System Boundaries & Sui Integration

**Mandatory reading before §1.** This section defines what is on-chain, what is not, and therefore what this audit covers.

Truslay's architecture is split into two halves: a **local SDK (Layers 1–6)** and an **on-chain Trust Core (Layers 7–8)**.

The local SDK evaluates policies and blocks actions deterministically **without connecting to the Sui blockchain**. Its decision path contains no RPC client: the layer that decides whether an action is permitted is local, synchronous and fail-closed.

The Sui blockchain — and the smart contracts in this repository — is used **only** for:

1. **Layer 7 (Anchor):** immutably recording the local ledger roots.
2. **Sponsored transactions:** executing gasless USDC payments and managing agent identity via zkLogin, where the network fee is paid by Truslay's sponsor account instead of the user.

| Layer / component | Where it runs | Relationship to Sui | Audit scope |
|---|---|---|---|
| Layers 1–6 (policy evaluation, action blocking) | Local SDK, TypeScript/JavaScript | None. No RPC and no blockchain call in the decision path | **Out of scope** |
| Layer 7 — Anchor | Sui, written by the payment/ledger path | Anchors local ledger roots; the modules in this repository contribute the immutable identity and approval records that path writes | **In scope — the two modules only** |
| Layer 8 — Trust Core state | Sui (`Agent`, `SpendingPolicy` objects) | Identity and spending limits consumed by the payment path | **In scope — the two modules only** |
| USDC settlement (`Coin<USDC>` movement) | Sui, executed by the payment/wallet flow | Moves the coin the policy approved | **Out of scope** (no coin code in this package) |
| Console, API, deployment (Next.js, Cloudflare, Dokploy) | Off-chain infrastructure | Reads chain data; never decides policy | **Out of scope** |

**Therefore, this audit scope is strictly limited to the on-chain logic of `spending_policy.move` and `agent_identity.move`. The local SDK logic is out of scope.**

Three clarifications, so the auditor does not have to ask for them:

- **This repository contains no SDK code.** There is no TypeScript, JavaScript, Next.js, package manifest, `node_modules/`, build output or deployment configuration in it — only the two Move modules, the Move manifest, the Move unit tests and Markdown documentation. Nothing here calls the SDK, and the SDK does not link against anything here.
- **The modules never touch a coin.** Neither module imports `sui::coin`, holds a balance, splits or transfers USDC. They record and bound *approvals*; the `Coin<USDC>` movement happens in the settlement path outside this package. That is why the policy cannot prove that a payment occurred (§7).
- **Where the two halves meet.** The on-chain approval is the record the anchored ledger and the payment path rely on; the local SDK's evaluation is what blocks the action in the local-first flow. They are independent today: nothing on-chain proves the local decision ran, and no on-chain state is required for it to run. Note also that these two modules expose no Merkle-root or anchoring primitive: the anchor write is performed by the payment/ledger path that submits transactions against them. Testing that boundary is legitimately in scope, even though the SDK itself is not.

---

## 1. What the system does, in one paragraph

Truslay lets a company give an AI agent permission to pay for things — API calls, subscriptions, services — without handing the agent a company credit card with no limits. Two on-chain records make that possible: an **agent identity** ("this is the agent, and it is allowed to act") and a **spending policy** ("this agent may spend up to X per payment and Y per day, and only to these recipients"). The company owns both records. The agent cannot change them, and neither can anyone else.

---

## 2. User flow, step by step

### Step 1 — The company creates the agent

The company (the "principal") registers the agent. Registration records three things: the company's own wallet address as the owner, a fingerprint (hash) of the API key the agent will use, and a switch that starts in the "active" position.

The company never puts the real API key on the blockchain — only its fingerprint. If someone reads the blockchain, they learn nothing that would let them impersonate the agent.

### Step 2 — The company defines the spending rules

The company creates a spending policy tied to that agent and chooses:

- the **maximum per payment** (for example $50),
- the **maximum per day** (for example $500).

A brand-new policy starts with an **empty list of allowed recipients**, and an empty list means "pay no one". The company must explicitly add each payee before any payment can be approved.

### Step 3 — The company adds approved recipients

Each recipient is added by the company's wallet. Only the owner can add recipients, and only the owner can later revoke the agent.

### Step 4 — The agent asks for permission to pay

When the agent wants to pay someone, the request goes through Truslay, which asks the policy: *is this agent still the one this policy governs, is the amount positive, is the payee on the list, is the amount under the per-payment cap, and does it still fit in today's remaining budget?*

If any answer is "no", the request is refused and nothing is recorded. If every answer is "yes", the amount is counted against today's budget and an approval notice is written to the public record. The agent's request is then carried out by the payment flow.

### Step 5 — The day resets by itself

The daily counter does not reset at midnight. It resets **24 hours after the last reset**, and only when the next payment is checked. A policy that sits idle for three days still has its old counter, but the first payment after the 24-hour mark resets it to zero first. This prevents anyone from squeezing two days of budget into one calendar day at midnight.

### Step 6 — The company can shut an agent down

The company can revoke the agent at any moment. Revocation is recorded permanently: the identity stays on the public record (so old references remain meaningful) but is marked inactive. There is no way to switch it back on; a new agent must be registered instead.

**Important, stated plainly:** revoking marks the *identity* inactive, and every system that reads the identity can see it. In this version the spending policy does **not** read that flag, so revocation alone does not stop the policy from approving payments. Read §7 before relying on revocation as an emergency stop.

---

## 3. Business rules

| Rule | What it means in practice |
|---|---|
| **Per-payment cap** | No single payment may exceed the amount the company set. A payment exactly equal to the cap is allowed. |
| **Daily budget** | All payments in a 24-hour window must add up to no more than the daily amount. The window starts when the policy is created and restarts after each 24-hour period of activity. |
| **Recipient list (whitelist)** | Money can only go to payees the company added. An empty list blocks everything. Payees cannot be removed in the current version — a new policy is needed to narrow the list. |
| **Agent binding** | A policy only answers for the agent it was created for. It cannot be reused to authorize a different agent. |
| **Ownership** | Only the company's own wallet may add payees or revoke the agent. Neither action can be performed by the agent, by Truslay staff, or by a third party. |
| **Revocation** | Revoking an agent is permanent and irreversible on-chain. The record is kept for auditing. |
| **No custody** | The contracts never hold, move or create money. They are the rulebook and the ledger of approvals; the payment itself is executed by the wallet flow that calls them. |
| **Amounts** | All amounts are whole numbers of the smallest unit of USDC (one USDC = 1,000,000 units). Fractional cents cannot be expressed; rounding is decided before the request reaches the contract. |
| **Public record** | Agent registrations, revocations, policy creation, payee additions and approvals are all written to the public blockchain record and can be read by anyone. No amounts, balances or payees are secret. |

---

## 4. Real-world examples

### Example 1 — A support agent with a small allowance

*Andina Logistics* runs a customer-support agent that may buy SMS credits from two providers.

- Per payment: **$50**. Per day: **$500**. Allowed payees: `sms-provider-a`, `sms-provider-b`.
- The agent buys $12 of credits three times: $36 counted, $464 left for the day.
- At 23:00 the agent tries a $600 purchase: refused, because it is above the $50 per-payment cap.
- At 02:00 (next day, but only 3 hours later) it tries another $50: refused if the day's total would exceed $500 — the 24-hour window, not the calendar day, is what counts.

### Example 2 — Procurement agent that is switched off mid-incident

*Café del Sur* gives a procurement agent a policy of **$200 per payment / $2,000 per day** to pay two approved suppliers.

At 10:14 the security team notices the agent's API key leaked. The owner revokes the agent. The identity record stays on-chain marked inactive, and the company registers a fresh agent with a new key fingerprint and a new policy. The old policy remains on-chain as a historical record.

*In this version, revoking the identity does not by itself stop the old policy from approving payments (§7), so the incident runbook must also disable the payment path off-chain until the remediation is deployed.*

### Example 3 — Agency paying freelancers

A design studio authorises an agent to pay three freelancers, **$150 per payment / $900 per day**.

The studio adds the three freelancers to the list. A fourth freelancer joins the team: until the studio adds that address, every attempt to pay them is refused — the agent cannot add payees itself, even if it is convinced the invoice is legitimate.

---

## 5. How Truslay's SDK fits in

The SDK is the agent's side of the conversation. It does not contain the rules; it asks the contracts.

1. The agent's request (payee, amount) is assembled locally, in Layers 1–6.
2. The policy is evaluated locally and deterministically. A refusal surfaces to the agent immediately, with no network call and no payment attempted.
3. If the request passes locally, the payment path executes it as a sponsored USDC transaction, and the approval is recorded against the policy on-chain as Layer 7 evidence (§0). That approval transaction must be signed by the wallet that owns the policy — see §7.
4. The outcome (including the approval record) is reported back to the Truslay console.

From the company's point of view, the console shows: which agents exist, which are active, what each policy allows, how much has been spent today, and every payee on each list. The console reads this from the public blockchain record; it cannot change it — only the company's own wallet can.

**Current limitation, stated plainly:** in this version the contract records the approval and counts it against the budget, but the payment that follows is a separate step in the SDK flow. The contract does not physically attach the approval to the payment, so a payment path that skips the policy check is not blocked by the contract itself. A second limitation is that the policy record is owned by the company's wallet, so the approval transaction must be signed by that wallet — the agent's key alone cannot submit it. Auditors should treat both gaps as in scope; they are listed in `SPECIFICATION.md` §5, §6 and §12.

---

## 6. Platform integration: identity, gas, currency and human approval

This section describes how the contracts are meant to sit inside the wider Truslay platform. It is deliberately explicit about which of these behaviours are **on-chain** (in the two audited modules) and which live **off-chain** (SDK, console, sponsor, payment rail), because the two are easy to confuse in a product description.

### 6.1 Identity: zkLogin and the agent's key

Sui **zkLogin** lets a person control a Sui address using an existing web account (Google, Apple, and similar) instead of a seed phrase. The address is derived from the provider's identity token plus a salt, a short-lived session key signs transactions, and no private key or seed phrase is ever stored. The blockchain sees only an ordinary address and an ordinary signature.

How that interacts with these contracts:

- The contracts never mention zkLogin. They see an `address` and a `TxContext` sender, and that is all they can see.
- An `Agent` object is owned by an address. If the principal's address comes from zkLogin, then only a valid zkLogin session for that web account can sign for the agent and the policy — the seed is still never stored, and the company can lose access only by losing the web account, not by losing a file.
- The **agent's own credential is not a wallet**. `Agent.api_key_hash` fingerprints an API key that the agent's runtime presents to Truslay's backend. That key has no on-chain authority: it cannot sign, cannot move objects and cannot call any function. It exists to let the backend prove "this request comes from this agent" and to let an auditor see that a credential was bound and later revoked.
- Consequence: an agent cannot sign for a wallet owned by the principal. Any flow that needs a signature from the principal's address (today, every approval — see §7) needs the principal's session, not the agent's key.

### 6.2 Sponsored transactions: who pays the gas

Sui lets one account pay the gas for a transaction that another account signs: the **sender** authorises the action, the **gas owner** pays for it. Truslay can therefore sponsor gas so the company experiences the flow as gasless.

What sponsorship does and does not change:

- It changes **who pays** the network fee. The fee is paid in SUI, not USDC, and it is not part of the policy's daily budget.
- It does **not** grant the sponsor any authority. A sponsor cannot move the company's objects, cannot add a payee, and cannot approve a payment; a sponsored transaction still needs the signature of whoever owns the objects it touches.
- It does **not** relax the limits. The policy counts USDC amounts only; a heavily sponsored day produces exactly the same budget consumption as a self-funded one.
- It does **not** remove the signature requirement described in §7 — sponsorship pays the fee, it does not sign for the principal.

### 6.3 Currency: USDC, six decimals

All monetary amounts in the contracts are `u64` values described as **USDC base units**. On Sui, USDC uses six decimals, so:

| Human amount | Stored value |
|---|---|
| $0.01 | `10_000` |
| $1.00 | `1_000_000` |
| $50.00 | `50_000_000` |
| $500.00 | `500_000_000` |

Points that matter for audit and operations:

- **No fractions below one base unit.** Rounding happens before the request reaches the contract; the contract only compares integers.
- **The contract does not know the coin type.** It never imports `sui::coin` and never sees a `Coin<USDC>`. The guarantee "this amount is USDC" comes from the settlement layer, not from the policy. An integrator that passed SUI amounts into a USDC-configured policy would be comparing incomparable numbers, and the contract could not detect it.
- **Gas is separate.** Fees are paid in SUI by the sender or the sponsor (§6.2) and never count against the policy's dollar limits.
- **No exchange rate or price feed.** The policy does not convert anything, so a USDC amount means the same thing at every moment.

### 6.4 Human-in-the-loop (HITL) and Contract Clause E4

The requirement is that certain payments must be approved by a human before they happen. **Neither audited module has a `requires_human_approval` flag, an approval queue, an approver list, or any record of a per-payment human decision.** There is no on-chain field a reviewer could point to and call "the human approval".

What exists today, and how it maps to the requirement:

| Control | Where it lives | Is it a per-payment human approval? |
|---|---|---|
| Adding a payee to the allowlist | On-chain, `add_recipient`, owner only | No — it is a one-time human authorisation of a *payee*, not of an amount |
| Creating or replacing the policy and its limits | On-chain, `create_policy` | No — a human authorisation of a *budget* |
| Signing the approval transaction | Sui object ownership (the policy is owned by the principal's address) | Incidentally yes, in the current caller model: the principal must sign every `evaluate_transfer`, which is human approval by construction |
| Approving a specific invoice in the console | Off-chain, Truslay backend | Not recorded on-chain; invisible to an auditor of the contracts |

That last row of the third item is the awkward part of the current design: because the policy object is owned by the principal, every approval needs the principal's signature, which gives strong HITL but defeats autonomous, gasless agent payments. If the caller model is changed so the agent can submit approvals alone (a likely remediation), the per-payment human approval disappears with it, and a real HITL mechanism would then have to be built — for example a `requires_human_approval` flag with an approver address, a pending-approval queue object, and an `approve`/`reject` pair restricted to the approver.

`[TODO: Clarificar con equipo]` Does Clause E4 require a per-payment on-chain approval record, or is an off-chain approval plus an on-chain payee/budget authorisation sufficient? The answer decides whether HITL is a documentation item or a contract feature.

---

## 7. What this version does not do

Written for the audit sponsor and for operations, so no one assumes a guarantee the code does not provide. Each item is a finding in `AUDIT_FINDINGS_INTERNAL.md` and an open item in `SPECIFICATION.md` §12.

| Not provided | Consequence in practice |
|---|---|
| **Revocation does not reach the policy** | Revoking an agent marks the identity inactive but the policy keeps approving its payments. The kill switch is inert on the spending path. |
| **The approval is not tied to the payment** | The policy records and charges an approval, but the payment is a separate step nothing forces or verifies. A payment path that skips the policy is not blocked. |
| **The agent cannot submit approvals alone** | The policy object belongs to the company's wallet, so that wallet must sign each approval. Autonomy is limited by the signature requirement until the caller model changes. |
| **No pause, no limit changes, no payee removal** | Limits are fixed at creation and payees can only be added. There is no on-chain emergency stop for a live policy; incident response is off-chain, or a new policy. |
| **No per-payment human-approval record** | HITL exists only as the payee/budget authorisation and, incidentally, the owner's signature (§6.4). |
| **No reactivation, no key rotation** | A revoked agent is permanently retired; rotating a credential means a new agent and a new policy. |
| **No clock-window guarantee** | The daily budget restarts on first use after 24 hours, so two full budgets can be spent minutes apart across a boundary. |
| **No on-chain upgrade guarantee** | The published package can be upgraded by whoever holds the upgrade capability, unless that capability is burned at publish. Limits that look immutable in the source can be changed by an upgrade. |

None of this is hidden in the code: the contracts are minimal, and every gap above is the absence of code, not a defect in what is there. That is precisely why they belong in the audit and in the incident runbook.

---

*Document version 1.2 — adds the mandatory System Boundaries & Sui Integration section (§0). Prepared for HackenProof Contract No. 23112026/01.*
