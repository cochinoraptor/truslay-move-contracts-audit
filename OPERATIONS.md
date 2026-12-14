# Operations — Key Custody and Incident Handling

**Package:** `agent_firewall` (Sui Move 2024)
**Branch:** `pre-mainnet/hackenproof-notes`, built from tag `v1.0.0-audited` (`b51150c`)
**Status:** this document is post-audit hardening. It is **not** part of the audited tag
`v1.0.0-audited` and does not change the audited code.

This document states how to hold the governance keys in production. The code places no limit on who
holds the two `AdminCap` objects (see `SPECIFICATION.md` §14.6). The rules below are therefore policy,
not code. Follow them or the audit's assumptions do not hold.

---

## 1. Rule: the `AdminCap` must be held in a multisig

> **In production, the `AdminCap` must be held in a multisig, for example a Gnosis Safe. A single key
> must never hold it.**

Two separate capabilities exist, and both follow this rule:

| Capability | Controls | Effect if lost or stolen |
|---|---|---|
| `agent_firewall::spending_policy::AdminCap` | create policy, set limits, add and remove recipients, bind identity, pause, unpause, revoke | the holder can change any limit or payee, and can revoke any policy |
| `agent_firewall::agent_identity::AdminCap` | update metadata, revoke an identity, penalize reputation | the holder can switch off any identity, and can edit reputation |

The two caps are deliberately separate. A compromise of one must not give the powers of the other.
Store them in separate safes, with separate signers where the team size allows it.

**Why a multisig.** The cap is a transferable object (`key, store`). One key means one point of
failure: a lost key can lock every policy, and a stolen key can raise limits and add payees. A
multisig removes the single point of failure. The Sui native multisig account, or a Gnosis Safe on
Sui, can both hold the object.

**What the multisig does not change.** The cap is not a per-payment approval. It authorizes a budget
and a payee list. Everyday payments need no cap holder at all: the agent signs them.

---

## 2. Custody guidelines

### 2.1 Threshold

- Use **3-of-5** signatures on Sui: three keys must sign, and five keys are held, so two keys may be
  lost before control is lost.
- Put the five keys with five different people, in different places. Do not hold two keys on one
  device, and do not hold two keys by one person.
- For the identity cap, 2-of-3 is acceptable only if the pause path is covered by the policy owner
  (see §2.4).

### 2.2 Key storage

- Hardware wallets for every signer key. No hot keys, no keys in a cloud wallet, no keys in a shell
  history or a `.env` file.
- Write the signer set, the threshold and the object ids on paper, and keep copies in two separate
  physical locations.
- Keep one sealed recovery copy of the signer list and the multisig address with legal or the board,
  not with the operators.

### 2.3 Key rotation

- Rotate a signer key **at once** when a person leaves the team, when a device is lost, or when a
  key may have been exposed.
- On Sui a multisig address is derived from its signer set. A rotation therefore makes a **new
  multisig address**. Plan for this:
  1. Create the new multisig with the new signer set and the same threshold.
  2. Transfer the `AdminCap` object to the new multisig address. The cap has `store`, so this is a
     plain object transfer; the old signer set cannot move it after the transfer.
  3. Transfer the `UpgradeCap` the same way, if the team holds one.
  4. Confirm the new multisig can sign, and only then retire the old keys.
- Do the rotation in one planned window, and record the old and new addresses in the operations log.
- Rotate on a schedule as well: at least every 12 months, even with no incident.

### 2.4 The owner path is the fallback

`pause_policy_as_owner` and `unpause_policy_as_owner` need no capability: they check
`ctx.sender() == policy.owner`. Use this when the multisig is slow to sign:

- The policy owner can stop spending alone, during an incident.
- The owner cannot lift a pause that the admin set (`EPausedByAdmin`). Only the multisig can.
- `revoke_agent_as_owner` lets the identity owner stop an identity without the identity cap.

Keep the owner address under the same custody rules as the caps. A single owner key is a single point
of failure for the stop switch, so put the owner address behind a multisig too.

### 2.5 The `UpgradeCap`

- Hold the `UpgradeCap` in the same multisig, or burn it at publish to freeze the bytecode.
- If the team keeps it, add a timelock and a public notice before an upgrade. The cap can publish a
  compatible upgrade, and an upgrade can change every rule in this package (`SPECIFICATION.md` §10).
- Never hold the `UpgradeCap` on a hot key.

### 2.6 Separate duties

- The people who sign for the `AdminCap` should not be the people who operate the agent runtime.
- The agent key is a hot key by design; it may spend, and it can change nothing.
- Log every cap use (create, limits, allowlist, bind, pause, revoke) with the transaction digest, the
  signer, the time and the reason.

---

## 3. Incident checklist

1. **Stop the spending.** Owner path first: `pause_policy_as_owner` for the policy, or
   `revoke_agent_as_owner` for the identity. Both are one signature.
2. **Use the multisig.** `pause_policy` (reversible) or `revoke` (terminal, zeroes the limits).
   `revoke_agent` switches off every identity-aware path at once.
3. **Check the allowlist.** Remove a payee with `remove_recipient`; a proof issued before the removal
   now fails at consume (`ERecipientNotAllowed`).
4. **Write it down.** Keep the digests, the timeline and the signer set used.
5. **Rotate.** If a signer key may be exposed, rotate the multisig (§2.3).
6. **Replace, do not repair.** A revoked policy or identity is final. Register a new identity and
   create a new policy, then bind them.

---

## 4. What this document does not do

- It adds no on-chain rule. No `.move` file changed for it.
- It does not describe the SDK, the console or the deployment pipeline; those are out of audit scope.
- It does not replace `SPECIFICATION.md` §14.6, which states the same limitation in the technical
  record.

---

*Document version 1.0 — branch `pre-mainnet/hackenproof-notes` (post-audit hardening, not part of tag
`v1.0.0-audited`). Answers HackenProof pre-mainnet note 4. Contract No. 23112026/01.*
