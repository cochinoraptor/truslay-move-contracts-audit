# Test Report — Truslay Agent Firewall

Verbatim record of the reference build and test run for the final `agent_firewall` state, for
HackenProof Contract No. 23112026/01.

| Item | Value |
|---|---|
| Date | 2026-12-04 |
| UTC window | `2026-12-04T19:11Z` → `2026-12-04T19:15Z` |
| Host | Windows x86-64 (Git Bash) |
| Sui CLI | `sui 1.85.2-e36218779b8c` (official `mainnet-v1.85.2` release binary) |
| Package | `agent_firewall` (Move 2024, `edition = "2024.beta"`) |
| Code state | uncommitted working tree of the audit copy; git `HEAD` is `295839d4dac7f174ee61081d1aef03e37b6355a9` and the `agent_firewall` rewrite is the working-tree delta |
| Framework dependency | `rev = "framework/testnet"`, resolved to `25e8dad32548bef9386a084f45e5ef233817d81b` in `Move.lock` (environment `testnet`) |
| Result | build: success, **exit 0** · tests: **35 passed, 0 failed**, exit 0 |

**Status: all 35 tests passing — `sui move build` exit 0, `sui move test` exit 0, verified with Sui CLI
1.85.2 (`sui 1.85.2-e36218779b8c`).**

Source digests of the frozen files:

```
dab816fb8425c37f96de777df2bc94a217138722cb20e4d72e9674e27482f964 *sources/agent_identity.move   (345 lines)
40af34e236bb507a0713029120913a204b72b38cbe2888f83abc283e516b8d60 *sources/spending_policy.move  (667 lines)
12e3ced8c95f5e1c63a7fdb1d5a228de5e5c762f7052bee92e4776e43481e6c2 *sources/mock_usdc.move       (37 lines, test fixture, out of audit scope)
```

> This report supersedes the 2026-11-30 run (Sui 1.84.2, `truslay_contracts`, 23 tests) and the
> pre-execution statements in `SPECIFICATION.md` §12 and `DELIVERY_CHECKLIST.md` §3.
> The code under review is the final `agent_firewall` package; `sources/` was not modified by this run.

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
warning[WC02021]: duplicate alias
  ┌─ .\sources\mock_usdc.move:9:14
  │
9 │     use std::option;
  │              ^^^^^^ Unnecessary alias 'option' for module 'std::option'. This alias is provided by default

warning[WC04037]: deprecated usage
   ┌─ .\sources\mock_usdc.move:18:42
   │
18 │         let (treasury, metadata) = coin::create_currency(
   │                                          ^^^^^^^^^^^^^^^ The function 'sui::coin::create_currency' is deprecated: Use `coin_registry::new_currency_with_otw` instead

warning[WC09001]: unused alias
   ┌─ .\sources\spending_policy.move:37:22
   │
37 │     use sui::clock::{Self, Clock};
   │                      ^^^^ Unused 'use' of alias 'clock'. Consider removing it

warning[WC02021]: duplicate alias
   ┌─ .\sources\spending_policy.move:39:23
39 │     use sui::object::{Self, ID, UID};
warning[WC02021]: duplicate alias
39 │     use sui::object::{Self, ID, UID};
warning[WC02021]: duplicate alias
39 │     use sui::object::{Self, ID, UID};
warning[WC02021]: duplicate alias
40 │     use sui::transfer;
warning[WC02021]: duplicate alias
41 │     use sui::tx_context::{Self, TxContext};
warning[WC09001]: unused alias
41 │     use sui::tx_context::{Self, TxContext};
warning[WC02021]: duplicate alias
41 │     use sui::tx_context::{Self, TxContext};

warning[WC09002]: unused variable
    ┌─ .\sources\spending_policy.move:277:9
    │
277 │         ctx: &TxContext,
    │         ^^^ Unused parameter 'ctx'. Consider removing or prefixing with an underscore: '_ctx'

warning[WC09001]: unused alias
   ┌─ .\sources\agent_identity.move:19:22
19 │     use sui::clock::{Self, Clock};
warning[WC02021]: duplicate alias
21 │     use sui::object::{Self, UID};
warning[WC02021]: duplicate alias
21 │     use sui::object::{Self, UID};
warning[WC02021]: duplicate alias
22 │     use sui::transfer;
warning[WC02021]: duplicate alias
23 │     use sui::tx_context::{Self, TxContext};
warning[WC09001]: unused alias
23 │     use sui::tx_context::{Self, TxContext};
warning[WC02021]: duplicate alias
23 │     use sui::tx_context::{Self, TxContext};

warning[WC09011]: unused constant
   ┌─ .\sources\agent_identity.move:31:11
   │
31 │     const ENotAdmin: u64 = 1;
   │           ^^^^^^^^^ The constant 'ENotAdmin' is never used. Consider removing it.
```

The per-context `┌─`/`│` frames for the repeated `WC02021`/`WC09001` findings are collapsed above;
the full form of each is identical to the first example shown. Nineteen warnings, no errors.

**Reading of the warnings.** All nineteen are linter findings, not errors, and the build succeeded.
They are style only:

| Warning | Count | Where | Meaning |
|---|---|---|---|
| `WC02021` duplicate alias | 12 | both modules + `mock_usdc` | `use sui::object::{Self, …}` etc. are provided by default in Move 2024. |
| `WC09001` unused alias | 4 | both modules | `Self` imported but only the type is used. |
| `WC09002` unused variable | 1 | `spending_policy.move:277` (`bind_identity`'s `ctx`) | Parameter kept for signature symmetry. |
| `WC04037` deprecated usage | 1 | `mock_usdc.move:18` | `coin::create_currency` in the test fixture, superseded by `coin_registry`. |
| `WC09011` unused constant | 1 | `agent_identity.move:31` (`ENotAdmin`) | Left over from the address-based authorization model the `AdminCap` replaced. |

None was fixed: `sources/` is frozen for the audit. They are documented in `SPECIFICATION.md`
§1.3 and §12 rather than silently removed.

## 3. `sui move test`

Command: `sui move test` — exit 0. The command rebuilds the package first, so the warnings of §2
are printed above the results; they are omitted here.

```
Running Move unit tests
[ PASS    ] agent_firewall::spending_policy_tests::check_and_update_happy_path
[ PASS    ] agent_firewall::spending_policy_tests::check_with_identity_blocked_after_revoke
[ PASS    ] agent_firewall::spending_policy_tests::daily_limit_enforced
[ PASS    ] agent_firewall::spending_policy_tests::empty_allowlist_denies_every_recipient
[ PASS    ] agent_firewall::spending_policy_tests::expired_proof_cannot_be_consumed
[ PASS    ] agent_firewall::spending_policy_tests::generate_proof_happy_path
[ PASS    ] agent_firewall::spending_policy_tests::only_agent_can_spend
[ PASS    ] agent_firewall::spending_policy_tests::owner_can_pause_and_unpause
[ PASS    ] agent_firewall::spending_policy_tests::pause_blocks_spending
[ PASS    ] agent_firewall::spending_policy_tests::pause_unpause_roundtrip
[ PASS    ] agent_firewall::spending_policy_tests::paused_policy_issues_no_proof
[ PASS    ] agent_firewall::spending_policy_tests::per_tx_limit_enforced
[ PASS    ] agent_firewall::spending_policy_tests::proof_blocked_after_identity_revoke
[ PASS    ] agent_firewall::spending_policy_tests::proof_requires_bound_identity
[ PASS    ] agent_firewall::spending_policy_tests::revoke_blocks_everything
[ PASS    ] agent_firewall::spending_policy_tests::revoke_is_irreversible
[ PASS    ] agent_firewall::spending_policy_tests::set_limits_rejects_invalid
[ PASS    ] agent_firewall::spending_policy_tests::stranger_cannot_pause_as_owner
[ PASS    ] agent_firewall::spending_policy_tests::whitelist_allows_after_add_and_dedups
[ PASS    ] agent_firewall::spending_policy_tests::whitelist_enforced
[ PASS    ] agent_firewall::spending_policy_tests::window_does_not_reset_one_ms_before_day
[ PASS    ] agent_firewall::spending_policy_tests::zero_amount_aborts
[ PASS    ] agent_firewall::agent_identity_tests::assert_active_aborts_after_revoke
[ PASS    ] agent_firewall::agent_identity_tests::governor_penalizes_via_cap
[ PASS    ] agent_firewall::agent_identity_tests::identity_has_owner_and_metadata
[ PASS    ] agent_firewall::agent_identity_tests::penalize_floors_at_zero
[ PASS    ] agent_firewall::agent_identity_tests::record_action_aborts_after_revoke
[ PASS    ] agent_firewall::agent_identity_tests::record_action_builds_reputation
[ PASS    ] agent_firewall::agent_identity_tests::register_assigns_sequential_ids
[ PASS    ] agent_firewall::agent_identity_tests::register_rejects_empty_metadata
[ PASS    ] agent_firewall::agent_identity_tests::register_rejects_zero_agent_address
[ PASS    ] agent_firewall::agent_identity_tests::revoke_as_owner_rejects_stranger
[ PASS    ] agent_firewall::agent_identity_tests::revoke_is_idempotent
[ PASS    ] agent_firewall::agent_identity_tests::update_metadata_aborts_after_revoke
[ PASS    ] agent_firewall::agent_identity_tests::update_metadata_rotates_uri
Test result: OK. Total tests: 35; passed: 35; failed: 0
```

Test execution order is not stable across runs: the Sui runner executes test functions in parallel.

**Counts:** `tests/spending_policy_tests.move` 22, `tests/agent_identity_tests.move` 13, total 35.
There is no `tests/boundary_tests.move`: the boundary cases (empty allowlist, duplicate recipient,
one-millisecond-before-window, idempotent revoke) are folded into `spending_policy_tests.move`.

## 4. The test-harness fix applied before this run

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
and no source file was touched. After the fix: build exit 0 and 35/35 tests passing, including the
six assertions that had been failing with `EC11001` (`EEmptyInventory` on `take_shared`, code 3;
`ECantReturnObject` on `return_to_sender`, code 2) before the sequencing fix.

## 5. What this report does not cover

- **Events are not asserted.** `sui::test_scenario` gives a Move test no access to the event store,
  so the 18 event types are verified by inspection against `SPECIFICATION.md` §1.5 and §2.5.
- **No fuzzing, property testing or gas metering.** The invariants in `SPECIFICATION.md` §4 are
  argued by inspection and by these 35 tests. Contention on the shared objects (§7.6) and allowlist
  gas (§9) are not measured.
- **No published package.** The address is `0x0`; nothing here exercises a live deployment, real
  Circle USDC, or a sponsored transaction. The currency is `mock_usdc::MOCK_USDC`.
- **The `ApprovalProof` lifecycle is tested through consumption**, not through a real settlement
  service moving USDC.

See [`COVERAGE_MATRIX.md`](COVERAGE_MATRIX.md) for the edge case behind every test and for the
justification of each gap.
