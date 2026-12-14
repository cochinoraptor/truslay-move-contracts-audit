# Coverage Matrix — Edge Cases vs Tests

Every security-relevant edge case in the two audited modules, the test that exercises it, or the
justification for why it cannot be exercised by a Move unit test. Test names are the exact functions
in `tests/`; results are in [`TEST_REPORT.md`](TEST_REPORT.md).

Code state: remediated `agent_firewall` package on branch `pre-mainnet/hackenproof-notes`, built from
tag `v1.0.0-audited` (`b51150c`). **This branch is post-audit hardening and is not part of the audited
tag**: it adds the HackenProof pre-mainnet note 2 allowlist re-check at consume. Reference run:
`sui 1.85.2-e36218779b8c`, **61 tests passed, 0 failed**, build exit 0.

## 1. Spending policy — limits and the atomic gate

| # | Edge case | Expected behaviour | Coverage | Test |
|---|---|---|---|---|
| 1 | Spend within both limits through `check_and_update` | Accepted; `window_spent` and `total_spent` increase; `SpendApproved` emitted | Tested | `check_and_update_happy_path` |
| 2 | Spend from an address that is not `policy.agent` | Abort `ENotAgent` (1) | Tested | `only_agent_can_spend` |
| 3 | Amount above `max_per_tx` | Abort `EExceedsPerTx` (2), budget untouched | Tested | `per_tx_limit_enforced` |
| 4 | Second spend pushes the window above `max_daily` | Abort `EExceedsDaily` (3); the first spend stays counted | Tested | `daily_limit_enforced` |
| 5 | Zero amount | Abort `EInvalidAmount` (7) | Tested | `zero_amount_aborts` |
| 6 | Recipient not on the allowlist with `whitelist_required` | Abort `ERecipientNotAllowed` (4) | Tested | `whitelist_enforced` |
| 7 | Empty allowlist (fresh policy) | **Fail closed**: every recipient denied | Tested | `empty_allowlist_denies_every_recipient` |
| 8 | Adding a recipient, then adding the same one again | First add recorded; duplicate is a no-op; spend then allowed | Tested | `whitelist_allows_after_add_and_dedups` |
| 9 | One millisecond before the 24 h boundary | No roll; the spent amount still counts | Tested | `window_does_not_reset_one_ms_before_day` |
| 10 | `set_limits` with `max_per_tx == 0` or `max_per_tx > max_daily` | Abort `EExceedsPerTx` (2) / `EExceedsDaily` (3) | Tested | `set_limits_rejects_invalid` |
| 11 | Exact limit boundary (`amount == max_per_tx == max_daily`) | Accepted (bounds inclusive) | Partially: exercised inside `check_and_update_happy_path`; no dedicated test | `check_and_update_happy_path` |
| 12 | `remove_recipient` then spend to that recipient | Recipient no longer allowed; `RecipientRemoved` emitted | **Not tested** | Gap G1 |
| 13 | Allowlist at `MAX_RECIPIENTS` (128) | Abort `ETooManyRecipients` (12) | **Not tested** | Gap G2 |
| 14 | `create_policy` / `add_recipient` with `@0x0` | Abort `EZeroAddress` (8) | **Not tested** (code path documented in `SPECIFICATION.md` §2.7) | Gap G3 |
| 15 | `set_limits` lowering `max_daily` below the current `window_spent` | Accepted by `set_limits`; the next spend aborts `EExceedsDaily` until the window rolls (fail closed) | **Not tested** | Gap G4 |
| 16 | Replay of a debit across policy instances | Impossible: separate object, separate counters | N/A by construction | — |

### 1.1 Rolling 24 h window (TRSLSCA-8)

The window is rolling, not fixed. `roll_window` stores each spend with its timestamp and recomputes the budget as the sum inside `(now - 24h, now]` on every check, so there is no reset point (TRSLSCA-8 option 2, sliding window).

| # | Edge case | Expected behaviour | Coverage | Test |
|---|---|---|---|---|
| W1 | Spend at `t = DAY - 1 ms`, then the full cap again at `t = 2*DAY - 2 s` | Abort `EExceedsDaily` (3): the first spend is still inside `(now - 24h, now]` | **Tested** | `window_prorated_carry_bypass_aborts` |
| W2 | Spend the full cap, then try 1 unit at exactly `t = DAY` | Abort `EExceedsDaily` (3): the boundary spend still counts | **Tested** | `window_boundary_does_not_double_budget` |
| W3 | Spend the full cap, then wait two days | Budget is usable again; the ledger drops the old entry | **Tested** | `window_reopens_after_two_days` |
| W4 | Ledger reaches `MAX_SPEND_ENTRIES` (64) with more than 64 spends in a window | Spends are grouped into 22.5-min buckets stamped with the bucket end; no merge and no drift | Tested | `ledger_handles_more_than_64_spends_in_a_window` |

## 2. Spending policy — pause, revoke, proof lifecycle

| # | Edge case | Expected behaviour | Coverage | Test |
|---|---|---|---|---|
| 17 | Spend while paused | Abort `EPolicyPaused` (5) | Tested | `pause_blocks_spending` |
| 18 | Pause then unpause | Limits preserved; spend works again | Tested | `pause_unpause_roundtrip` |
| 19 | Owner path `pause_policy_as_owner` / `unpause_policy_as_owner` | Owner may freeze and resume without the cap | Tested | `owner_can_pause_and_unpause` |
| 20 | Stranger calls `pause_policy_as_owner` | Abort `ENotOwner` (9) | Tested | `stranger_cannot_pause_as_owner` |
| 21 | Spend on a revoked policy | Abort `EPolicyRevoked` (6) | Tested | `revoke_blocks_everything` |
| 22 | Revoke then try to restore spending (`set_limits`, `unpause`) | Abort `EPolicyRevoked`; limits stay zero | Tested | `revoke_is_irreversible` |
| 23 | `generate_approval_proof` after all controls pass | Proof minted, budget debited, `ApprovalProofIssued` emitted | Tested | `generate_proof_happy_path` |
| 24 | Proof on a policy with `identity_bound == false` | Abort `EIdentityNotBound` (13) | Tested | `proof_requires_bound_identity` |
| 25 | Proof after the identity is revoked | Abort `EAgentRevoked` (2, from `agent_identity`) | Tested | `proof_blocked_after_identity_revoke` |
| 26 | `check_and_update_with_identity` after revocation | Abort `EAgentRevoked` (2) | Tested | `check_with_identity_blocked_after_revoke` |
| 27 | Proof generated while the policy is paused | Abort `EPolicyPaused` (5) | Tested | `paused_policy_issues_no_proof` |
| 28 | Consume an expired proof | Abort `EProofExpired` (10); object not burned | Tested | `expired_proof_cannot_be_consumed` |
| 29 | Consume the same proof twice | Impossible: `consume_approval_proof` takes the proof by value and deletes the `UID` | Type-level, not runtime | — (guaranteed by `ApprovalProof` having `key` without `copy`) |
| 30 | A proof that outlives its PTB | Impossible: `ApprovalProof` has `key` without `store`, so it cannot be transferred or held | Type-level, not runtime | — (TRSLSCA-2) |
| 31 | `validity_ms = 0` or above the 5-minute cap | Abort `EValidityTooLong` (14) at generation; no budget is debited | Tested | `proof_validity_zero_aborts`, `proof_validity_above_cap_aborts`, `poc_uncapped_validity_aborts` |
| 32 | Unused proof: budget refund | Impossible: the PTB must consume the proof or fail with `UnusedValueWithoutDrop`, and an abort reverts the debit | Type-level, not runtime | — |
| 33 | Proof consumed in the same PTB that minted it | Allowed: possession is the authorization; `consume_approval_proof` re-checks the policy, the identity and (when `whitelist_required` is set) the allowlist | Tested | `checked_consume_happy_path`, `generate_proof_happy_path`, `consume_rejects_recipient_removed_after_issue` |

### 2.1 Settlement re-checks (TRSLSCA-1)

`consume_approval_proof` and `proof_is_valid` take the policy and the identity, not only the proof.

| # | Edge case | Expected behaviour | Coverage | Test |
|---|---|---|---|---|
| C1 | Proof minted and consumed in one PTB while the policy is live and the bound identity is active | Proof burned; the PTB succeeds | **Tested** | `checked_consume_happy_path` |
| C2 | Proof minted, then the policy is paused by the owner, then consumed in the same PTB | Abort `EPolicyPaused` (5) | **Tested** | `checked_consume_blocked_after_owner_pause` |
| C3 | Proof minted, then the identity is revoked, then consumed in the same PTB | Abort `EAgentRevoked` (2) | **Tested** | `checked_consume_blocked_after_identity_revoke`, `poc_proof_invalid_after_identity_revoke` |
| C4 | Proof minted under policy A, settled against a different live policy B bound to the same identity | Abort `EIdentityMismatch` (11) on `proof.policy_id` | **Tested** | `checked_consume_rejects_proof_from_other_policy` |
| C5 | Proof whose `agent_id` differs from the supplied identity's `agent_id` | Abort `EIdentityMismatch` (11) | Covered by the same assertion; no dedicated test | `checked_consume_rejects_proof_from_other_policy` (policy check) |
| C6 | `validity_ms = u64::MAX - now` (the HackenProof PoC) | Abort `EValidityTooLong` (14); no proof, no debit | **Tested** | `poc_uncapped_validity_aborts` |
| C7 | `proof_is_valid` after the identity is revoked, while the window is open | Returns `false` | **Tested** | `poc_proof_invalid_after_identity_revoke` |

## 3. Agent identity

| # | Edge case | Expected behaviour | Coverage | Test |
|---|---|---|---|---|
| 34 | Two registrations | Sequential ids 1, 2; registry counter advances | Tested | `register_assigns_sequential_ids` |
| 35 | Registration records owner, agent and metadata | Identity readable through the views | Tested | `identity_has_owner_and_metadata` |
| 36 | Register with `@0x0` as the agent | Abort `EInvalidAgent` (4) | Tested | `register_rejects_zero_agent_address` |
| 37 | Register with an empty metadata URI | Abort `EMetadataTooLong` (3) | Tested | `register_rejects_empty_metadata` |
| 38 | Metadata rotation by the cap holder | New URI and `updated_ms` written | Tested | `update_metadata_rotates_uri` |
| 39 | `record_action` | `reputation += 1`; `AgentAction` emitted | Tested | `record_action_builds_reputation` |
| 40 | `penalize` by the cap holder | Reputation decreases by the amount | Tested | `governor_penalizes_via_cap` |
| 41 | `penalize` by more than the current reputation | Floors at 0, no underflow | Tested | `penalize_floors_at_zero` |
| 42 | Revoke twice | Idempotent: no abort, stays revoked | Tested | `revoke_is_idempotent` |
| 43 | `assert_active` on a revoked identity | Abort `EAgentRevoked` (2) | Tested | `assert_active_aborts_after_revoke` |
| 44 | `record_action` on a revoked identity | Abort `EAgentRevoked` (2) | Tested | `record_action_aborts_after_revoke` |
| 45 | `update_metadata` on a revoked identity | Abort `EAgentRevoked` (2) | Tested | `update_metadata_aborts_after_revoke` |
| 46 | `revoke_agent_as_owner` by a stranger | Abort `ENotOwner` (5) | Tested | `revoke_as_owner_rejects_stranger` |
| 47 | Metadata longer than 512 bytes | Abort `EMetadataTooLong` (3) | **Not tested** (only the empty case) | Gap G8 |
| 48 | Registry counter overflow (`ERegistryOverflow`) | Abort (6) | Unreachable in a test: requires 2^64 registrations | Documented gap |
| 49 | `binding` a revoked identity to a policy | Abort `EAgentRevoked` (2) from `bind_identity` | Tested | `bind_identity_rejects_revoked_identity` |
| 50 | `bind_identity` with an identity whose `agent` differs | Abort `EIdentityMismatch` (11) | **Not tested** on the binding path (11 is tested on the proof path) | Gap G10 |

## 4. Documented limitations (behaviour is the finding)

| Limitation | Status | Where documented |
|---|---|---|
| `check_and_update` takes no identity; it fails closed (`EIdentityRequired`, 15) once a policy is bound, so an unbound policy is the only one that can use it | **Fail-closed guard on bound policies**; unbound policies are an integration choice | `SPECIFICATION.md` §14.5 |
| `record_action` requires the identity owner or its agent, so no third party can inflate reputation; the score stays self-reported | **Closed by the sender check** | `SPECIFICATION.md` §14.2 |
| `ApprovalProof` is an internal capability, not a Circle-verified signature; only the same-PTB gate is an on-chain restriction | **Known** | `SPECIFICATION.md` §8, §14.1 |
| `consume_approval_proof` re-checks the policy, the identity and (when `whitelist_required` is set) the allowlist, but not the budget; the settler must compare `proof_amount` and `proof_recipient` | **Known; integration requirement** | `SPECIFICATION.md` §2.9, §8, §14.1 |
| `window_start_ms + DAY_MS` and `now + validity_ms` unchecked (unreachable overflow) | **Known, unreachable** | `SPECIFICATION.md` §14.4 |
| `ENotAdmin` constant unused | Removed (TRSLSCA-6); warning `WC09011` is gone | `REMEDIATION_SUMMARY.md` |
| Events not asserted by any test | `sui::test_scenario` exposes no event store | §7 below |

## 5. Classes that do not apply to this codebase

| Class | Verdict | Justification |
|---|---|---|
| **Reentrancy** | **N/A** | Move has no external calls, no dynamic dispatch, no fallback and no callbacks. A PTB can compose calls, but a transaction is atomic and cannot interleave with itself. The closest relative — approval separated from payment — is addressed by the same-PTB gate (`check_and_update`) and the single-use `ApprovalProof`. |
| **Signature replay** | **N/A** | The package verifies no signature, nonce or digest of its own; transaction authenticity is Sui's ed25519 scheme with built-in replay protection. `ApprovalProof` is consumed by value, not by signature. |
| **Proof replay across policies or identities** | **Covered by tests** | `consume_approval_proof` compares `proof.policy_id` and `proof.agent_id` with the supplied policy and identity (cases C4, C5). There is no unchecked consume path. |
| **Integer overflow / underflow** | **Covered** | Window arithmetic is `u64` and subtraction-based (`max_daily - window_spent`, saturating `penalize`); the lifetime total is `u128` (TRSLSCA-7), so it cannot overflow. The two unchecked additions are unreachable (`SPECIFICATION.md` §14.4). |
| **Access control bypass** | **Covered by tests** | Cases 2, 10, 20, 21, 25, 26, 36, 43–46, plus C2–C4 and `bind_identity_rejects_foreign_owner` / `bind_identity_rejects_second_identity`. |
| **Denial of service by unbounded work** | **Covered by construction** | Allowlist capped at 128; metadata capped at 512 bytes; the spend ledger is capped at 64 entries. `record_action`'s `kind` string is unbounded but caller-paid and limited to the identity owner or agent. |
| **Shared-object contention** | **Not testable in a unit test** | Requires a network with concurrent transactions (`SPECIFICATION.md` §7, item 6). |
| **Precision / decimals** | **N/A in scope** | Amounts are integers in micro-units; the modules perform no scaling and do not know the coin type (`BUSINESS_LOGIC.md` §6.3). |

## 6. Event coverage

| Events | Coverage | Why |
|---|---|---|
| `AgentRegistered`, `AgentMetadataUpdated`, `AgentRevoked`, `AgentAction`, `AgentPenalized`, `PolicyCreated`, `RecipientAdded`, `RecipientRemoved`, `LimitsUpdated`, `PolicyRevoked`, `PolicyPaused`, `PolicyUnpaused`, `IdentityBound`, `SpendApproved`, `ApprovalProofIssued`, `ApprovalProofConsumed` | **Not asserted in tests** | `sui::test_scenario` gives a Move test no access to the event store. Emitter sites and field lists are verified by inspection against `SPECIFICATION.md` §1.5 and §2.5. Asserting them needs an integration test against a running node, which this package does not include. |

## 7. Gaps register

| ID | Gap | Why it matters | Suggested test |
|---|---|---|---|
| G1 | `remove_recipient` untested | A swap-remove bug would let a revoked payee keep spending | add two recipients, remove one, expect `ERecipientNotAllowed` for the removed one |
| G2 | `MAX_RECIPIENTS` untested | The bound is the only thing preventing gas griefing | loop 128 `add_recipient` calls, expect the 129th to abort `ETooManyRecipients` |
| G3 | Zero-address paths untested | `EZeroAddress` guards recipient and agent fields | `create_policy` with `@0x0`; `add_recipient(@0x0)` |
| G4 | `set_limits` below `window_spent` untested | Documents the fail-closed state after a limit cut | spend 100, `set_limits(50, 50)`, expect `EExceedsDaily` |
| G6 | ~~`validity_ms = 0` untested~~ | **Closed**: `proof_validity_zero_aborts` asserts `EValidityTooLong` | — |
| G7 | Settlement-side verification untested | The proof is only as strong as the consumer's checks | integration test outside the package |
| G8 | Oversized metadata untested | Only the empty case is asserted | 513-byte `String` |
| G10 | `EIdentityMismatch` untested on the binding path | Binding a policy to a foreign identity | register two identities, bind the wrong one; the proof path already asserts 11 |
| W-1 | ~~Ledger merge at 64 entries untested~~ | **Closed** (note 1): buckets replaced the merge | `ledger_handles_more_than_64_spends_in_a_window` |

## 8. Summary

- **61 tests run**, all passing: 44 in the policy suite, 16 in the identity suite, 1 in the mock
  currency suite.
- **The remediation paths are covered**: the in-PTB settlement re-checks, the two path-freeze PoCs
  and the 5-minute cap (TRSLSCA-1), the atomic receipt (TRSLSCA-2), proof
  hand-off (TRSLSCA-2), the admin-pause latch (TRSLSCA-3), the fail-closed legacy gate (TRSLSCA-4),
  the sender check on `record_action` (TRSLSCA-5), the `u128` lifetime total (TRSLSCA-7), the rolling window
  and its boundary bypass (TRSLSCA-8), binding checks (TRSLSCA-9), the frozen mock handles
  (TRSLSCA-10) and the allowlist re-check at consume (pre-mainnet note 2).
- **Open gaps**: G1–G4, G7, G8 and G10. G5, G6, G9 and W-1 are closed. None is a security hole in the shipped
  code path, but each is an untested branch a reviewer should read line by line.
- **Two classes are excluded by construction** (reentrancy, signature replay) and two by the absence
  of a network (contention, settlement).

## 9. Remediation regression tests (TRSLSCA-1 … TRSLSCA-10)

| Finding | Path | Tests |
|---|---|---|
| TRSLSCA-1 | Proof TTL cap (5 min) and policy/identity binding at settlement | `proof_validity_zero_aborts`, `proof_validity_above_cap_aborts`, `poc_uncapped_validity_aborts`, `poc_proof_invalid_after_identity_revoke`, `checked_consume_happy_path`, `checked_consume_blocked_after_owner_pause`, `checked_consume_blocked_after_identity_revoke`, `checked_consume_rejects_proof_from_other_policy` |
| TRSLSCA-2 | Proof is an atomic in-PTB receipt | `checked_consume_happy_path`, `generate_proof_happy_path` |
| TRSLSCA-3 | Owner cannot overwrite or lift an admin pause | `owner_cannot_overwrite_admin_pause`, `owner_cannot_lift_admin_pause` |
| TRSLSCA-4 | Legacy gate fails closed on a bound policy | `check_and_update_rejects_bound_policy`, `check_and_update_rejects_bound_revoked_policy` |
| TRSLSCA-5 | `record_action` sender check | `record_action_rejects_stranger`, `record_action_allows_agent`, `record_action_allows_owner` |
| TRSLSCA-6 | Dead `governor` field, `governor()` view and `ENotAdmin` removed; multisig note added | — |
| TRSLSCA-7 | `total_spent` is `u128`; guard and `ESpendOverflow` removed | `total_spent_widens_past_u64_max`, `total_spent_accumulates_across_windows` |
| TRSLSCA-8 | Rolling 24 h ledger | `window_boundary_does_not_double_budget`, `window_prorated_carry_bypass_aborts`, `window_reopens_after_two_days` |
| TRSLSCA-9 | Binding owner check, one-way binding, revoked identity refused | `bind_identity_rejects_foreign_owner`, `bind_identity_rejects_second_identity`, `bind_identity_rejects_revoked_identity` |
| TRSLSCA-10 | Mock handles frozen (locked); burn not available in this framework revision | `init_freezes_metadata_and_treasury` |

## 10. Pre-mainnet hardening notes (not HackenProof findings)

These changes are on branch `pre-mainnet/hackenproof-notes`, built from tag `v1.0.0-audited`, and are
**not** part of the audited state.

| Note | Change | Tests |
|---|---|---|
| Note 1 | `record_spend` groups spends into 22.5-min buckets stamped with the bucket end; no merge and no drift, so a busy agent is not starved. Bounded over-count of at most one bucket, fail-closed | `ledger_handles_more_than_64_spends_in_a_window` |
| Note 2 | `consume_approval_proof` re-reads the allowlist when `whitelist_required` is set; `ERecipientNotAllowed` (4). `proof_is_valid` returns `false` in the same case | `consume_rejects_recipient_removed_after_issue` |
