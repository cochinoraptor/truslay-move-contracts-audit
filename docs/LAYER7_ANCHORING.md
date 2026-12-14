# Layer 7 Anchoring — How These Modules Contribute

Context for the auditor on the boundary between the audited modules and Truslay's Layer 7 (Anchor).
See `BUSINESS_LOGIC.md` §0 for the layer model and `SPECIFICATION.md` §3 and §13 for the flows.

## 1. What Layer 7 is, and who writes it

Truslay's platform is described in seven layers. **Layer 7 — Anchor** immutably records the roots of
the local ledger on Sui, so that a batch of settled payments can later be proven to have existed in a
given state.

The anchor is written by the **payment / ledger path**, not by the modules in this repository. That
path lives outside the audit scope (SDK, off-chain firewall, console, settlement). These two modules
contain no anchoring function: no root parameter, no accumulator, no anchor object, nothing that
hashes or stores a Merkle root. A reader looking for `anchor` in `sources/` will not find it by
design.

## 2. What the modules contribute to an anchor

The modules do not write the root, but they produce the on-chain evidence an anchor is checked
against. Five artifacts matter:

| Artifact | Type | Contribution |
|---|---|---|
| `AgentIdentity` | object (`agent_identity`) | The identity a ledger entry belongs to: `agent_id`, governing `owner`, operational `agent`, `revoked` at the time of the batch. |
| `AgentRegistered` / `AgentRevoked` / `AgentMetadataUpdated` | events | The identity timeline. An anchor covering period *P* can be correlated with which agents existed and which were revoked during *P*. |
| `SpendingPolicy<T>` + `PolicyCreated` / `IdentityBound` / `LimitsUpdated` | object + events | The limits and the identity binding that were in force. An anchor's entries can be checked against the policy that governed them. |
| `SpendApproved` | event (`validate_and_debit`) | The per-approval record: `policy_id`, `agent`, `amount`, `recipient`, `window_spent`, `nonce`. This is the artifact the ledger root is reconciled to. |
| `ApprovalProofIssued` / `ApprovalProofConsumed` | events | The proof lifecycle: which proof authorized which `(policy, amount, recipient)`, and that it was burned exactly once at settlement. |

`RecipientAdded` / `RecipientRemoved` complete the picture by recording when a payee entered or left
the allowlist, which is what makes a historical approval auditable after the fact.

## 3. Where the trust boundary sits

- **Emitted by these modules:** identity lifecycle, policy creation, allowlist changes, binding,
  pause/revoke, the approval decision with its amount and recipient, and the proof lifecycle. All
  permanent and public.
- **Written by the payment path, outside this package:** the ledger root itself, in its own
  transaction, together with the USDC movement.

The gap between the two is narrower than in the previous version, because the package now offers a
path the payment can be forced through:

- **With the atomic gate** (`check_and_update` / `check_and_update_with_identity` in the same PTB as
  the split and transfer), an unauthorized payment is impossible: the abort reverts the coin movement.
  The anchored amount can be reconciled to the `SpendApproved` event of the same transaction.
- **With an approval proof**, the proof cannot leave its PTB, so it can only support an anchor written
  in that same transaction; it cannot authorize a later settlement. Nothing proves that the amount
  anchored equals the amount authorized. The consumer must verify (`proof_amount`, `proof_recipient`,
  `proof_policy_id`, `proof_is_valid`) and then burn it with `consume_approval_proof`, which also
  checks that the proof belongs to the supplied policy and that its bound identity is active.

So Layer 7 anchoring is an **enforcement guarantee** only on the atomic path, and an **evidence
trail** on the proof path. An integrator must not use a proof to justify skipping the atomic gate
(`SPECIFICATION.md` §8.2, §14.1).

Where the root is physically stored — a shared anchor object, a dedicated event, or a hash committed
in a transaction — is a decision of that path and does not change the audited modules.

## 4. If anchoring ever moves into this package

That would be a scope change, not a fix to these modules. The natural shape is an entry function that
takes the root together with the proof that justifies it, consumes the `ApprovalProof` in the same
transaction, and refuses to anchor a batch that was never authorized by a `SpendingPolicy`. Half of
that already exists: `ApprovalProof` is `key` without `store` or `drop` and
`consume_approval_proof` deletes it, so an anchor function could consume the proof in the same
transaction it writes the root.
Nothing of the sort exists today, and this repository deliberately does not add it: the audited code
is delivered as reviewed.
