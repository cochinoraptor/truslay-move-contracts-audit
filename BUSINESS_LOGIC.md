# Business Logic — Truslay Agent Spending Controls

*Plain-language description for non-developers (audit sponsor, legal, operations).*
*Contract reference: HackenProof Contract No. 23112026/01.*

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

### Example 3 — Agency paying freelancers

A design studio authorises an agent to pay three freelancers, **$150 per payment / $900 per day**.

The studio adds the three freelancers to the list. A fourth freelancer joins the team: until the studio adds that address, every attempt to pay them is refused — the agent cannot add payees itself, even if it is convinced the invoice is legitimate.

---

## 5. How Truslay's SDK fits in

The SDK is the agent's side of the conversation. It does not contain the rules; it asks the contracts.

1. The agent's request (payee, amount) is assembled by the SDK.
2. The SDK submits the request to the spending policy on-chain, signed by the agent's key.
3. If the policy refuses, the SDK surfaces the refusal to the agent and no payment is attempted.
4. If the policy approves, the SDK proceeds with the payment through the agent's wallet, and reports the outcome (including the approval record) back to the Truslay console.

From the company's point of view, the console shows: which agents exist, which are active, what each policy allows, how much has been spent today, and every payee on each list. The console reads this from the public blockchain record; it cannot change it — only the company's own wallet can.

**Current limitation, stated plainly:** in this version the contract records the approval and counts it against the budget, but the payment that follows is a separate step in the SDK flow. The contract does not physically attach the approval to the payment, so a payment path that skips the policy check is not blocked by the contract itself. Auditors should treat that gap as in scope; it is listed in `SPECIFICATION.md` §7.

---

*Document version 1.0 — prepared for HackenProof Contract No. 23112026/01.*
