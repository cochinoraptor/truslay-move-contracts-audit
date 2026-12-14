# Test Report — Truslay Agent Firewall

Verbatim record of the reference build and test run for the remediated `agent_firewall` state, for
HackenProof Contract No. 23112026/01.

| Item | Value |
|---|---|
| Date | 2026-12-14 |
| Host | Windows x86-64 (Git Bash) |
| Sui CLI | `sui 1.85.2-e36218779b8c` (official `mainnet-v1.85.2` release binary) |
| Package | `agent_firewall` (Move 2024, `edition = "2024.beta"`) |
| Code state | branch `pre-mainnet/hackenproof-notes`, built from tag `v1.0.0-audited` (`b51150c`), plus the HackenProof pre-mainnet notes 1 and 2 (61 tests). **Not part of the audited tag.** The audited baseline is `main` at `3088b55` |
| Framework dependency | `rev = "framework/testnet"`, resolved to `25e8dad32548bef9386a084f45e5ef233817d81b` in `Move.lock` (environment `testnet`) |
| Result | build: success, **exit 0** · tests: **61 passed, 0 failed**, exit 0 |

**Status: all 61 tests passing — `sui move build` exit 0, `sui move test` exit 0, verified with Sui CLI
1.85.2 (`sui 1.85.2-e36218779b8c`).**

Source digests (`spending_policy.move` changed for note 2; `agent_identity.move` and `mock_usdc.move` are unchanged by TRSLSCA-9 and TRSLSCA-10):

```
89cb20ce9a580c8addd992ebcaa2dd14e3f13466cd9261236953aeb67c598db2 *sources/agent_identity.move   (354 lines)
f4fdd223fb9c5643070b0ed4320cae1d8a4ae67a49c7462d5f1a9ab144942ce5 *sources/spending_policy.move  (808 lines)
7560c8904b581b74305d2d6d0417cdfdbe48cb50923d682cc06af6f7f245bf88 *sources/mock_usdc.move       (55 lines, test fixture, out of audit scope)
```

> This report supersedes the 2026-12-04 run (Sui 1.85.2, `agent_firewall`, 35 tests) and the
> 2026-11-30 run (Sui 1.84.2, `truslay_contracts`, 23 tests).
> The code under review is the remediated `agent_firewall` package. `sources/agent_identity.move` changed
> only for the TRSLSCA-6 deletion (unused `governor` field, `governor()` view, `ENotAdmin` constant);
> `spending_policy.move` now also carries the pre-mainnet notes 1 and 2 (time-bucketed ledger and
> allowlist re-check at consume), which are **not** part of tag `v1.0.0-audited`; `mock_usdc.move` is
> unchanged.

---

## 1. `sui --version`

```
sui 1.85.2-e36218779b8c
```

## 2. `sui move build`

Command: `sui move build` — exit 0.

```
[NOTE] Dependencies on Sui, MoveStdlib, Bridge, DeepBook, and SuiSystem are automatically added, but this feature is disabled for your package because you have explicitly included dependencies on Sui. Consider removing these dependencies from `Move.toml`.
INCLUDING DEPENDENCY MoveStdlib
INCLUDING DEPENDENCY Sui
BUILDING agent_firewall
```

The build prints **18 linter warnings and no errors**. The per-context `┌─`/`│` frames are collapsed
here; the warning type and source location of each finding are listed below.

| Warning | Count | Where | Meaning |
|---|---|---|---|
| `WC02021` duplicate alias | 12 | both modules + `mock_usdc` | `use sui::object::{Self, …}` etc. are provided by default in Move 2024. |
| `WC09001` unused alias | 4 | both modules | `Self` imported but only the type is used. |
| `WC09002` unused variable | 1 | `spending_policy.move` (`bind_identity`'s `ctx`) | Parameter kept for signature symmetry. |
| `WC04037` deprecated usage | 1 | `mock_usdc.move` (`coin::create_currency`) | Test fixture; superseded by `coin_registry`. |

None was fixed: `sources/` is frozen for the audit. They are documented in `SPECIFICATION.md`
§1.3 and §12 rather than silently removed.

## 3. `sui move test`

Command: `sui move test` — exit 0. The command rebuilds the package first, so the warnings of §2
are printed above the results; they are omitted here.

```
Running Move unit tests
[ PASS    ] agent_firewall::spending_policy_tests::bind_identity_rejects_foreign_owner
[ PASS    ] agent_firewall::spending_policy_tests::bind_identity_rejects_revoked_identity
[ PASS    ] agent_firewall::spending_policy_tests::bind_identity_rejects_second_identity
[ PASS    ] agent_firewall::spending_policy_tests::check_and_update_happy_path
[ PASS    ] agent_firewall::spending_policy_tests::check_and_update_rejects_bound_policy
[ PASS    ] agent_firewall::spending_policy_tests::check_and_update_rejects_bound_revoked_policy
[ PASS    ] agent_firewall::spending_policy_tests::check_with_identity_blocked_after_revoke
[ PASS    ] agent_firewall::spending_policy_tests::checked_consume_blocked_after_identity_revoke
[ PASS    ] agent_firewall::spending_policy_tests::checked_consume_blocked_after_owner_pause
[ PASS    ] agent_firewall::spending_policy_tests::checked_consume_happy_path
[ PASS    ] agent_firewall::spending_policy_tests::checked_consume_rejects_proof_from_other_policy
[ PASS    ] agent_firewall::spending_policy_tests::consume_rejects_recipient_removed_after_issue
[ PASS    ] agent_firewall::spending_policy_tests::daily_limit_enforced
[ PASS    ] agent_firewall::spending_policy_tests::empty_allowlist_denies_every_recipient
[ PASS    ] agent_firewall::spending_policy_tests::expired_proof_cannot_be_consumed
[ PASS    ] agent_firewall::spending_policy_tests::generate_proof_happy_path
[ PASS    ] agent_firewall::spending_policy_tests::ledger_handles_more_than_64_spends_in_a_window
[ PASS    ] agent_firewall::spending_policy_tests::only_agent_can_spend
[ PASS    ] agent_firewall::spending_policy_tests::owner_can_pause_and_unpause
[ PASS    ] agent_firewall::spending_policy_tests::owner_cannot_lift_admin_pause
[ PASS    ] agent_firewall::spending_policy_tests::owner_cannot_overwrite_admin_pause
[ PASS    ] agent_firewall::mock_usdc_tests::init_freezes_metadata_and_treasury
[ PASS    ] agent_firewall::spending_policy_tests::pause_blocks_spending
[ PASS    ] agent_firewall::spending_policy_tests::pause_unpause_roundtrip
[ PASS    ] agent_firewall::spending_policy_tests::paused_policy_issues_no_proof
[ PASS    ] agent_firewall::spending_policy_tests::per_tx_limit_enforced
[ PASS    ] agent_firewall::spending_policy_tests::poc_proof_invalid_after_identity_revoke
[ PASS    ] agent_firewall::spending_policy_tests::poc_uncapped_validity_aborts
[ PASS    ] agent_firewall::spending_policy_tests::proof_blocked_after_identity_revoke
[ PASS    ] agent_firewall::spending_policy_tests::proof_requires_bound_identity
[ PASS    ] agent_firewall::spending_policy_tests::proof_validity_above_cap_aborts
[ PASS    ] agent_firewall::spending_policy_tests::proof_validity_zero_aborts
[ PASS    ] agent_firewall::spending_policy_tests::revoke_blocks_everything
[ PASS    ] agent_firewall::spending_policy_tests::revoke_is_irreversible
[ PASS    ] agent_firewall::spending_policy_tests::set_limits_rejects_invalid
[ PASS    ] agent_firewall::spending_policy_tests::stranger_cannot_pause_as_owner
[ PASS    ] agent_firewall::spending_policy_tests::total_spent_accumulates_across_windows
[ PASS    ] agent_firewall::spending_policy_tests::total_spent_widens_past_u64_max
[ PASS    ] agent_firewall::agent_identity_tests::assert_active_aborts_after_revoke
[ PASS    ] agent_firewall::spending_policy_tests::whitelist_allows_after_add_and_dedups
[ PASS    ] agent_firewall::agent_identity_tests::governor_penalizes_via_cap
[ PASS    ] agent_firewall::spending_policy_tests::whitelist_enforced
[ PASS    ] agent_firewall::agent_identity_tests::identity_has_owner_and_metadata
[ PASS    ] agent_firewall::spending_policy_tests::window_boundary_does_not_double_budget
[ PASS    ] agent_firewall::agent_identity_tests::penalize_floors_at_zero
[ PASS    ] agent_firewall::spending_policy_tests::window_does_not_reset_one_ms_before_day
[ PASS    ] agent_firewall::agent_identity_tests::record_action_aborts_after_revoke
[ PASS    ] agent_firewall::spending_policy_tests::window_prorated_carry_bypass_aborts
[ PASS    ] agent_firewall::agent_identity_tests::record_action_allows_agent
[ PASS    ] agent_firewall::agent_identity_tests::record_action_allows_owner
[ PASS    ] agent_firewall::spending_policy_tests::window_reopens_after_two_days
[ PASS    ] agent_firewall::spending_policy_tests::zero_amount_aborts
[ PASS    ] agent_firewall::agent_identity_tests::record_action_builds_reputation
[ PASS    ] agent_firewall::agent_identity_tests::record_action_rejects_stranger
[ PASS    ] agent_firewall::agent_identity_tests::register_assigns_sequential_ids
[ PASS    ] agent_firewall::agent_identity_tests::register_rejects_empty_metadata
[ PASS    ] agent_firewall::agent_identity_tests::register_rejects_zero_agent_address
[ PASS    ] agent_firewall::agent_identity_tests::revoke_as_owner_rejects_stranger
[ PASS    ] agent_firewall::agent_identity_tests::revoke_is_idempotent
[ PASS    ] agent_firewall::agent_identity_tests::update_metadata_aborts_after_revoke
[ PASS    ] agent_firewall::agent_identity_tests::update_metadata_rotates_uri
Test result: OK. Total tests: 61; passed: 61; failed: 0
```

Test execution order is not stable across runs: the Sui runner executes test functions in parallel.

**Counts:** `tests/spending_policy_tests.move` 44, `tests/agent_identity_tests.move` 16,
`tests/mock_usdc_tests.move` 1, total 61. There is no `tests/boundary_tests.move`: the boundary
cases (empty allowlist, duplicate recipient, one-millisecond-before-window, idempotent revoke) are
folded into `spending_policy_tests.move`.

## 4. The test-harness fix applied to the earlier suite

The suites initially failed to compile against the final sources with two errors:

```
error[EC04007]: incompatible types
  ── tests/spending_policy_tests.move:500 (and :583)
```

Cause: the harness still used `spending_policy::mint_admin_for_testing` for calls into
`agent_identity`, whose `AdminCap` is a **different type**. The fix is confined to `tests/`:

- a `take_identity_admin` helper that mints an `agent_identity::AdminCap` through
  `agent_identity::mint_admin_for_testing` (the runner does not execute `init`);
- the two call sites now use that cap instead of the spending-policy cap;
- a cap minted this way cannot be returned with `scenario.return_to_sender()` (that requires a
  value taken from an address), so it is sent back with `sui::transfer::public_transfer`;
- shared objects are only visible to the *next* transaction, so the harness advances the scenario
  after `share_registry_for_testing` and at the end of the bounded-setup helper.

No assertion, abort code or expectation was changed, the two `AdminCap` structs were **not** merged,
and no source file was touched.

## 5. What this report does not cover

- **Events are not asserted.** `sui::test_scenario` gives a Move test no access to the event store,
  so the event types are verified by inspection against `SPECIFICATION.md` §1.5 and §2.5.
- **No fuzzing, property testing or gas metering.** The invariants in `SPECIFICATION.md` §4 are
  argued by inspection and by these 61 tests. Contention on the shared objects (§7.6) and allowlist
  gas (§9) are not measured.
- **No published package.** The address is `0x0`; nothing here exercises a live deployment, real
  Circle USDC, or a sponsored transaction. The currency is `mock_usdc::MOCK_USDC`.
- **The `ApprovalProof` lifecycle is tested through consumption**, not through a real settlement
  service moving USDC.

See [`COVERAGE_MATRIX.md`](COVERAGE_MATRIX.md) for the edge case behind every test and for the
justification of each gap.
