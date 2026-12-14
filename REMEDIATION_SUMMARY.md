# HackenProof Remediation — Preliminary Report 11.12.2026

Branch: `remediation/hackenproof-2026`, HEAD at the branch tip
Base commit: `3088b55` (frozen state that was audited)
Scope: Truslay Move contracts (`agent_firewall`)

All 10 findings are resolved. At tag `v1.0.0-audited` (`b51150c`) the test suite has 59
tests, and all 59 pass. Branch `pre-mainnet/hackenproof-notes` (post-audit hardening, **not** part
of the audited tag) adds the HackenProof pre-mainnet note 1 (time-bucketed ledger) and note 2
(allowlist re-check at consume), and runs 61 tests. The other artifacts (README, SPECIFICATION, BUSINESS_LOGIC, DELIVERY_CHECKLIST, docs/)
describe this same remediated code.

## Fixes

| ID | Severity | Fix | Commit |
| --- | --- | --- | --- |
| TRSLSCA-1 | Medium | **Fully resolved.** The proof lifetime is capped at `MAX_PROOF_VALIDITY_MS` (300,000 ms = 5 min); a request outside `0 < validity_ms <= 300,000` aborts with `EValidityTooLong` (14). `consume_approval_proof` and `proof_is_valid` now take `&SpendingPolicy<T>` and `&AgentIdentity` and check five things: `proof.policy_id == object::id(policy)`, `!policy.revoked`, `!policy.paused`, `proof.agent_id == identity.agent_id`, and `assert_active(identity)`. `proof_is_valid` returns `false` when any check fails. The separate `consume_approval_proof_checked` was removed; policy-free settlement no longer exists. | `266c59e`, settlement re-checks in `fix(hackenproof): bind approval proofs to their policy and identity` |
| TRSLSCA-2 | Low | **Fully resolved (option b).** `ApprovalProof` has `key` without `store` or `drop`, so it is an atomic in-PTB receipt. `transfer_approval_proof` and `expire_approval_proof` were deleted, and the `ApprovalProofExpired` event was removed. The docs no longer describe a transfer-to-settlement or expiry path. | `1591b5b`, deletion in this TRSLSCA-2 change |
| TRSLSCA-3 | Low | New `paused_by_admin` flag. `unpause_policy_as_owner` aborts with `EPausedByAdmin` when the admin set the pause. `pause_policy_as_owner` also aborts with `EPausedByAdmin`, because re-pausing used to overwrite the flag with `false` and let the owner lift an admin pause. Only the admin cap clears it. | `bd0f52e`, fix in `fix(hackenproof): TRSLSCA-3 - Prevent owner from bypassing admin pause` |
| TRSLSCA-4 | Low | `check_and_update` fails closed (`EIdentityRequired`) once a policy is bound to an identity. Callers must use `check_and_update_with_identity`, which enforces the kill switch. | `35236d4` |
| TRSLSCA-5 | None | `record_action` takes `&TxContext` and aborts with `ENotAuthorized` unless the sender is the identity owner or its agent. | `e5273a5` |
| TRSLSCA-6 | None | **Dead code removed; centralization documented.** `AgentRegistry.governor`, the unused `ENotAdmin` constant and the `governor()` view were deleted, so no field is written and never read. `AdminCap` keeps `key, store`: `transfer::transfer` accepts a `key`-only object, and `store` is only needed by `public_transfer` (generic code, test harness, custody tooling). Authority is possession of the object, never `store`. The global `AdminCap` is a centralized control point. In production, this capability will be held by a multisig or governance object to mitigate the risk of a single point of failure, as recommended by HackenProof. | `d7592c1`, deletion in this TRSLSCA-6 change |
| TRSLSCA-7 | None | **Resolved by widening.** `SpendingPolicy.total_spent` is `u128` and `validate_and_debit` adds `(amount as u128)`, so the lifetime sum cannot overflow and the policy cannot be bricked by a high total. The `ESpendOverflow` guard and the constant (16) were deleted; codes 17–19 keep their numbers. `total_spent()` now returns `u128`. Two regression tests cover it: a total seeded above `u64::MAX` and the reported vector (2^63 limits over three windows). | `18a557c`, widening in this TRSLSCA-7 change |
| TRSLSCA-8 | None | **Resolved with the report's option 2 (sliding window), and documented as such.** `roll_window` replaces the fixed 24h reset. Every accepted spend is stored with its timestamp, and the budget is the sum of the spends inside `(now - 24h, now]`. A spend counts for a full 24h, so no set of spends less than 24h apart can exceed `max_daily`. There is no fixed window and no reset point. The documentation now says this explicitly in `SPECIFICATION.md` §14.4, `README.md` and `BUSINESS_LOGIC.md`, so no text claims a fixed window. The report's option 1 ("keep the fixed window as documented") does not apply: the fixed reset no longer exists in this branch. | `baa01d8`, docs aligned in this TRSLSCA-8 change |
| TRSLSCA-9 | None | **Fully resolved.** `bind_identity` requires `identity.owner == policy.owner` (`EIdentityOwnerMismatch`, 17), refuses a second, different identity (`EAlreadyBound`, 18), requires the agent address to match (`EIdentityMismatch`, 11) and calls `assert_active`, so a revoked identity can never be bound. The rebind function suggested as an option was **not added**: strict immutability is stricter, because it removes every path that could replace a bound or revoked identity, and it adds no privileged entry point. Operator tooling must bind by identity object id, not by agent address. Three regression tests: `bind_identity_rejects_foreign_owner`, `bind_identity_rejects_second_identity`, `bind_identity_rejects_revoked_identity`. | `94785ba`, test added in this TRSLSCA-9 change |
| TRSLSCA-10 | None | **Fully resolved.** `mock_usdc::init` freezes `CoinMetadata` and `TreasuryCap` instead of transferring them. A frozen cap is locked: `coin::mint` needs `&mut TreasuryCap`, and no mutable reference can exist after `init`, so nobody can mint and nobody can change the metadata. The burn option is **not** used: `coin::destroy_treasury_cap` does not exist in this framework revision (pinned at `25e8dad`), and `TreasuryCap` has no `drop`. `mock_usdc` is a test-only module: do not use it in production. | `3c67b1a`, verified in this TRSLSCA-10 change |

## Behaviour changes for integrators

- `agent_identity::record_action` has one new argument: `ctx: &TxContext`.
- `spending_policy::check_and_update` reverts on a policy that is bound to an
  identity. Use `check_and_update_with_identity` for those policies.
- `generate_approval_proof` rejects `validity_ms` of 0 or above 300,000 ms with
  `EValidityTooLong` (the old name `EInvalidValidity` is gone; the number is still 14).
- `consume_approval_proof` and `proof_is_valid` now take the policy and the identity
  as their first two arguments. `proof_is_valid` returns `false` when the policy is
  paused or revoked, the identity is revoked, or the proof belongs to another policy.
- `ApprovalProof` can no longer leave the PTB that mints it, and the mint and the
  consume must be in the same PTB. `transfer_approval_proof` and
  `expire_approval_proof` no longer exist.
- `consume_approval_proof_checked` was removed. Its checks are inside
  `consume_approval_proof`, so there is no policy-free settlement path.
- `bind_identity` needs the identity owner to be the policy owner.
- `mock_usdc` no longer mints after `init`; a demo that needs supply must use its
  own test coin.

## Residual notes

- TRSLSCA-1 is fully resolved. The PTB must pass the live policy and identity to
  `consume_approval_proof`; the caller must still compare `proof_amount` and
  `proof_recipient` with the payment, because the allowlist and the budget are
  checked only at issuance.
- TRSLSCA-8 uses a rolling ledger, not a prorated carry. The budget is the sum of
  every spend whose timestamp is inside `(now - 24h, now]`, and a spend stops
  counting exactly 24h after it happens. Enforced limit: no set of spends less
  than 24h apart can exceed `max_daily`. The ledger holds at most 64 entries
  (`MAX_SPEND_ENTRIES`). At that cap the two front entries merge into one with the
  newer timestamp, so the merged amount counts at least as long as its parts.
  That merge is conservative: it can deny a spend, it can never allow one that
  the exact ledger denies.
- TRSLSCA-6 is a documentation fix. `AdminCap` keeps `store` because the harness
  and custody tooling use `public_transfer`; `init` itself could use
  `transfer::transfer` on a `key`-only cap. The cap belongs on a multi-sig or
  custody address in production.

## Final test result (audited tag `v1.0.0-audited`)

`sui move test` → `Test result: OK. Total tests: 59; passed: 59; failed: 0`

On branch `pre-mainnet/hackenproof-notes` (note 2 added): `Test result: OK. Total tests: 61;
passed: 61; failed: 0` (44 policy + 16 identity + 1 mock).

Regression tests: `owner_cannot_overwrite_admin_pause`, `owner_cannot_lift_admin_pause`
(TRSLSCA-3), `proof_validity_above_cap_aborts`, `proof_validity_zero_aborts`,
`poc_uncapped_validity_aborts`, `poc_proof_invalid_after_identity_revoke`,
`checked_consume_blocked_after_identity_revoke`, `checked_consume_happy_path`,
`checked_consume_blocked_after_owner_pause`,
`checked_consume_rejects_proof_from_other_policy` (TRSLSCA-1);
`checked_consume_happy_path` and `generate_proof_happy_path` (TRSLSCA-2),
`record_action_rejects_stranger`, `record_action_allows_agent`, `record_action_allows_owner` (TRSLSCA-5),
`check_and_update_rejects_bound_policy`, `check_and_update_rejects_bound_revoked_policy` (TRSLSCA-4),
`total_spent_widens_past_u64_max`, `total_spent_accumulates_across_windows` (TRSLSCA-7), `window_boundary_does_not_double_budget`,
`window_prorated_carry_bypass_aborts`, `window_reopens_after_two_days`
(TRSLSCA-8), `bind_identity_rejects_foreign_owner`,
`bind_identity_rejects_second_identity` (TRSLSCA-9),
`init_freezes_metadata_and_treasury` (TRSLSCA-10).

Two `#[test_only]` helpers make the last findings reachable: `spending_policy::set_totals_for_testing`
seeds the running totals above `u64::MAX` for the TRSLSCA-7 tests, and `mock_usdc::publish_for_testing`
runs the same publish path as `init`, which the test runner never executes.
