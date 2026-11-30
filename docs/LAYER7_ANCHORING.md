# Layer 7 Anchoring — How These Modules Contribute

Context for the auditor on the boundary between the audited modules and Truslay's Layer 7
(Anchor). See `BUSINESS_LOGIC.md` §0 for the layer model and `SPECIFICATION.md` §3 and §11 for the
inter-contract flow.

## 1. What Layer 7 is, and who writes it

Truslay's platform is described in seven layers. **Layer 7 — Anchor** is the layer that immutably
records the roots of the local ledger on Sui, so that a batch of settled payments can later be
proven to have existed in a given state.

The anchor is written by the **payment / ledger path**, not by the modules in this repository.
That path lives outside the audit scope (SDK, off-chain firewall, console). These two modules
contain no anchoring function at all: there is no root parameter, no accumulator, no anchor object,
and nothing that hashes or stores a Merkle root. A reader looking for `anchor` in `sources/` will
not find it by design, not by omission.

## 2. What the modules contribute to an anchor

The modules do not write the root, but they produce the on-chain evidence an anchor is checked
against. Four artifacts matter:

| Artifact | Type | Contribution |
|---|---|---|
| `Agent` | object (`agent_identity`) | The identity a ledger entry belongs to. Its object ID is the `agent_id` a policy and an anchor entry reference; `owner` binds that identity to a principal; `active` records lifecycle state at the time of the anchor. |
| `AgentRegistered` / `AgentRevoked` | events | The identity timeline. An anchor covering period *P* can be correlated with exactly which agents existed and which were revoked during *P*. |
| `SpendingPolicy` + `PolicyCreated` | object + event | The limits that were in force for that agent (per-transaction maximum, daily budget, owner). An anchor's entries can be checked against the policy that governed them. |
| `TransferApproved` | event | The per-payment record: `policy_id`, `agent_id`, `recipient`, `amount_usdc`, `daily_spent_usdc`, `timestamp_ms`. This is the artifact the ledger root is reconciled to: for each ledger entry the payment path anchors, there should be a matching approval with the same recipient and amount inside the same daily window. |

`RecipientAdded` completes the picture by recording when each payee entered the allowlist, which
is what makes a historical approval auditable after the fact.

## 3. Where the trust boundary sits

- **Emitted by these modules:** identity lifecycle, policy creation, allowlist changes, and the
  approval decision with its amount, recipient and timestamp. These are permanent and public.
- **Written by the payment path, outside this package:** the ledger root itself, in its own
  transaction, together with the USDC movement.

The gap between the two is real and already documented as an internal finding (INT-002,
`SPECIFICATION.md` §12 item 2): `evaluate_transfer` returns no value and mints no capability, so
nothing on-chain requires the payment path to have called it, and nothing proves that the amount
anchored equals the amount approved. Until a hot-potato or capability is introduced, Layer 7
anchoring is an **evidence trail**, not an enforcement guarantee: it is only as strong as the
payment path's discipline in calling the policy first.

Where the root is physically stored - a shared anchor object, a dedicated event, or a hash
committed in a transaction - is a decision of that path and does not change the audited modules.

## 4. If anchoring ever moves into this package

That would be a scope change, not a fix to these modules. The shape would be an entry function that
takes the root together with the approval that justifies it, consumes the approval as a hot potato,
and refuses to anchor a batch that was never evaluated by `SpendingPolicy`. Nothing of the sort
exists at commit `2309caf`, and this repository deliberately does not add it: the audited code is
delivered as reviewed.
