# Internal Audit Findings — Truslay Agent Firewall

**Status:** INTERNAL — not part of the HackenProof submission package.
**Purpose:** record every logic bug, security risk and code smell raised during documentation QA, and
their status in the final `agent_firewall` code, so the team has a remediation backlog.
**Contract reference:** HackenProof Contract No. 23112026/01.
**Code state:** the `agent_firewall` package in this working tree (git `HEAD` `295839d`, with the
rewrite as the uncommitted delta). Build exit 0, 35/35 tests passing with `sui 1.85.2-e36218779b8c`.

These findings were raised against the **previous** source (`truslay_contracts`, 211/105 lines,
`evaluate_transfer`, owned objects). The current code is a rewrite that closes most of them. Each
entry below states the original issue, its status now, and the code that decides that status.

---

## 1. Status summary

| ID | Original issue | Severity then | Status now | Decided by |
|---|---|---|---|---|
| INT-001 | Revocation was never enforced on the policy path | HIGH | **Resolved on identity-aware paths; open on the legacy gate** | `assert_identity_binding` → `agent_identity::assert_active` in `check_and_update_with_identity` and `generate_approval_proof`; `check_and_update` still takes no identity |
| INT-002 | Approval was not bound to the payment (no hot potato) | HIGH | **Resolved for the atomic path; mitigated for proofs** | Same-PTB `check_and_update` + transfer; `ApprovalProof` (`key`, no `drop`, single use) |
| INT-003 | No on-chain emergency stop | HIGH | **Resolved** | `pause_policy`, `pause_policy_as_owner`, `unpause_policy(_as_owner)`, `revoke`, `set_limits` |
| INT-004 | The agent key could not call the approval path | HIGH | **Resolved** | Policy is shared; `ctx.sender() == policy.agent` |
| INT-005 | Object ownership and `owner` field could diverge (`store` + `public_transfer`) | MEDIUM | **Resolved** | `SpendingPolicy` / `AgentIdentity` are `key`-only and shared; authorization is field- or cap-based |
| INT-006 | Two full budgets at a window boundary | MEDIUM | **Open** | `validate_and_debit` sets `window_start_ms = now` |
| INT-007 | Recipient identifiers were unnormalised opaque bytes | MEDIUM | **Resolved** | `recipient: address`, `@0x0` rejected with `EZeroAddress` |
| INT-008 | Unbounded allowlist growth, no removal | MEDIUM | **Resolved** | `MAX_RECIPIENTS = 128`, `remove_recipient` (swap-remove) |
| INT-009 | `api_key_hash` public, non-unique, unbound | MEDIUM | **Obsolete; replaced by a new trade-off** | No hash on-chain at all; `agent` address is immutable (rotation needs a new identity) |
| INT-010 | `create_policy` validated nothing | MEDIUM | **Resolved** | `agent != @0x0`, `max_per_tx > 0`, `max_per_tx <= max_daily` |
| INT-011 | `E_ARITHMETIC_OVERFLOW` was dead code | LOW | **Resolved** | Subtraction-based budget math; the constant no longer exists |
| INT-012 | Unchecked timestamp addition | LOW | **Open (unreachable)** | `window_start_ms + DAY_MS`, now also `now + validity_ms` |
| INT-013 | Revocation irreversible, no reactivation | LOW | **Accepted by design** | `revoked` latches in both modules; D7/D14 decisions |
| INT-014 | Unused `_ctx`; abort code `0` collided across modules | LOW | **Mostly resolved** | Codes are 1–6 and 1–13 (no `0`); `bind_identity`'s `ctx` is still unused (`WC09002`) |
| INT-015 | `assert_active` / `verify_agent` had no caller | INFO | **Resolved** | Called from `spending_policy` |
| INT-016 | `record_action` is permissionless (new in the rewrite) | MEDIUM | **Open, documented** | No `&AdminCap`, no sender check; only `!revoked` |
| INT-017 | `ApprovalProof` is not a Circle-verified signature (new) | HIGH (design) | **Open, documented** | No allowance on Sui; only the same-PTB gate restricts payment |
| INT-018 | Two `AdminCap`s + an unconstrained `UpgradeCap` (new) | MEDIUM | **Open, operational** | Both caps minted to the publisher in `init`; nothing constrains upgrades |

---

## 2. Resolved findings

### INT-001 — revocation is now enforced on the identity-aware paths

**Then:** `evaluate_transfer` compared a copied `ID` and never imported `agent_identity`, so a
revoked agent still obtained approvals.

**Now:** `spending_policy` imports `agent_identity` and calls `assert_active` through
`assert_identity_binding`, which runs on both identity-aware entry points:

```move
fun assert_identity_binding<T>(policy: &SpendingPolicy<T>, identity: &AgentIdentity) {
    assert!(policy.identity_bound, EIdentityNotBound);
    assert!(agent_identity::agent_id(identity) == policy.agent_identity_id, EIdentityMismatch);
    assert!(agent_identity::agent_of(identity) == policy.agent, EIdentityMismatch);
    agent_identity::assert_active(identity);   // last: a revoked agent always aborts here
}
```

`bind_identity` also refuses a revoked identity, so a revocation cannot be bypassed by binding a
fresh policy to an old identity.

**Remaining scope:** `check_and_update` (the legacy signature used by the current firewall) does not
take the identity, by contract with the frozen client (`firewall/src/sui/contracts.ts`). It is
covered by INT-001a below.

### INT-002 — the approval is bound to the payment on the atomic path

**Then:** the approval was an event; nothing forced or proved that the payment followed.

**Now:** two mechanisms, with different strengths.

- **Atomic gate.** `check_and_update` is called in the same PTB as `coin::split` +
  `transfer::public_transfer`, so an abort reverts the payment. The transaction digest is the proof;
  there is no artifact to replay and no window in which an approval exists without the payment.
- **Proof path.** `generate_approval_proof` returns `ApprovalProof` (`key`, no `drop`), which must be
  consumed or transferred, and `consume_approval_proof` deletes it. Single use is type-enforced. It
  is still an attestation rather than an enforcement device for external settlement (INT-017).

### INT-003 — emergency stops exist

`pause_policy` / `pause_policy_as_owner` (reversible), `unpause_policy` / `unpause_policy_as_owner`,
`revoke` (irreversible, zeroes both limits), and `set_limits`. The owner path exists so an owner whose
`AdminCap` sits in custody or a multisig can still stop spending. Events: `PolicyPaused`,
`PolicyUnpaused`, `PolicyRevoked`, `LimitsUpdated`.

### INT-004 — the agent can submit approvals itself

**Then:** the policy was owned, so only its owner could pass it by `&mut`; an autonomous agent could
not drive the flow.

**Now:** `SpendingPolicy` is shared and both spend paths assert `ctx.sender() == policy.agent`. The
agent signs; the principal does not have to. This is also what makes the flow compatible with
sponsored transactions (the agent is the sender; Truslay is the gas owner).

### INT-005 — ownership can no longer diverge from the `owner` field

`SpendingPolicy` and `AgentIdentity` are `key`-only (no `store`) and shared, so no external module can
`public_transfer` or wrap them. Authority is checked against `policy.owner`, `identity.owner`,
`policy.agent` and the two `AdminCap` types — never against object ownership.

### INT-007 / INT-008 — recipients are addresses, bounded and removable

`recipient: address`, `@0x0` rejected (`EZeroAddress`), duplicates ignored, `MAX_RECIPIENTS = 128`
(`ETooManyRecipients`), `remove_recipient` performs `index_of` + `swap_remove` (order not preserved,
no-op if absent). The O(n) scan is now bounded by 128.

### INT-010 — `create_policy` validates its inputs

`agent != @0x0` (`EZeroAddress`), `max_per_tx > 0` (`EExceedsPerTx`), `max_per_tx <= max_daily`
(`EExceedsDaily`). `set_limits` re-validates both invariants and refuses on a revoked policy.

### INT-011 / INT-015 — dead overflow guard and uncalled guard

The budget check is subtraction-based (`amount <= max_daily - window_spent`), so no overflow guard is
needed and `E_ARITHMETIC_OVERFLOW` is gone. `assert_active` now has callers.

---

## 3. Open findings

### INT-001a — `check_and_update` still ignores the identity (MEDIUM)

`check_and_update(policy, amount, recipient, clock, ctx)` checks sender, revoked, paused, amount,
window and allowlist — but not `identity.revoked`. Revoking the identity therefore does not stop this
path; only pausing or revoking the **policy** does.

**Why it stays:** the signature is frozen against the client contract. `check_and_update_with_identity`
exists and is the recommended replacement for Q1 2027; adopting it needs no further `.move` change.
**Until then:** incident response must pause or revoke the policy.

### INT-006 — window boundary (MEDIUM)

`validate_and_debit` rolls the window to `now` on the first check after `window_start_ms + DAY_MS`. Two
full budgets can be spent minutes apart across a boundary. A strict rolling window would need
per-spend accounting, not a two-field window.

### INT-012 — unchecked timestamp addition (LOW, unreachable)

`window_start_ms + DAY_MS` and `now + validity_ms` are unchecked `u64` additions, unreachable for
~584 million years of clock time. `validity_ms = 0` is a related operator footgun: the proof is
expired at issuance and the budget is already debited.

### INT-013 — irreversibility is deliberate

`revoked` latches in both modules; no unrevoke exists. Accepted as a product decision (D7 for
identity, D14 for policy). It means a mistaken revocation costs a new identity and a new policy, and
that an identity cannot be reused after an incident.

### INT-016 — `record_action` is permissionless (MEDIUM)

```move
public fun record_action(identity: &mut AgentIdentity, kind: String, amount: u64,
                         recipient: address, clock: &Clock) { ... }
```

No `&AdminCap`, no `ctx.sender()` check — only `assert_active`. Any caller can increment an active
identity's `reputation` and emit a fabricated `AgentAction`. Consequences: reputation and the action
log are self-reported and must not be treated as independently verified; the governor's `penalize`
is a correction, not a proof. **Documented limitation; scheduled to be closed in Q1 2027** by adding
an `AdminCap` parameter (or a signer check) to this function. The change is additive in call shape but
breaking for the firewall's call sites, so it is batched with the Q1 2027 integration.

### INT-017 — a proof is not a Circle-verified authorization (HIGH, design)

Sui has no ERC-20 allowance and Circle's `usdc::USDC` exposes no `approve`. `ApprovalProof` is an
on-chain attestation that a settlement service **chooses** to honour; it is not a signature Circle
verifies, and it does not by itself restrict a transfer. Only the same-PTB gate does that. The
risk is integration-side: any consumer that treats a proof as permission to skip the atomic gate
removes the package's only on-chain enforcement. Documented in `SPECIFICATION.md` §8 and §14.1, and
in the header comment of `spending_policy.move`.

### INT-018 — governance and upgrade surface (MEDIUM, operational)

Two `AdminCap` types are minted to the publisher at `init` (one per module, deliberately not merged).
Nothing constrains who holds them, how many exist, or who holds the `UpgradeCap`; a compatible
upgrade can rewrite function bodies and therefore every invariant in `SPECIFICATION.md` §4. Before
mainnet: move both caps to a multisig, decide the upgrade policy, and publish the disposition.

---

## 4. Test coverage gaps that belong to this register

The suite is 35/35 green, but ten branches are untested; the list with suggested tests is the G1–G10
register in [`docs/COVERAGE_MATRIX.md`](docs/COVERAGE_MATRIX.md) §7. The highest-value three:
`remove_recipient` (G1), `MAX_RECIPIENTS` (G2), and the `expire_approval_proof` / `validity_ms = 0`
pair (G5, G6).

---

## 5. Recommended remediation order

1. **Move the firewall to `check_and_update_with_identity`** (INT-001a) — smallest change, restores the
   kill switch on the live path.
2. **Decide the governance disposition** (INT-018) — caps to a multisig, upgrade policy fixed.
3. **Gate `record_action`** (INT-016) — Q1 2027, with the `AdminCap` parameter.
4. **State the settlement contract for proofs** (INT-017) — write down that the consumer must check
   `proof_amount` / `proof_recipient` / `proof_policy_id` / `proof_is_valid`, and that it must not
   replace the atomic gate.
5. **Fix the window semantics** (INT-006 + INT-012) — rolling accounting instead of restart-on-use.
6. **Close the ten test gaps** (G1–G10) and add event assertions in an integration test.

---

*Internal document, version 2.0 — rewritten for the final `agent_firewall` code: status of the 15
original findings plus three raised by the rewrite (`record_action` permissionless, `ApprovalProof`
not Circle-verified, governance/upgrade surface). Baseline rev. 1.1 described `truslay_contracts` at
`2309caf`. Companion to `SPECIFICATION.md` §4, §5, §6, §8 and §14 and to
`docs/COVERAGE_MATRIX.md` §7.*
