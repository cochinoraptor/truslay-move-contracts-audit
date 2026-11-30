# Test Report — Truslay Move Contracts

Verbatim output of the reference build and test run, for HackenProof Contract No. 23112026/01.

| Item | Value |
|---|---|
| Date | 2026-11-30 |
| Local time | 10:45–10:46 SAPST (UTC-5) |
| UTC window | `2026-11-30T15:45:51Z` → `2026-11-30T15:46:42Z` |
| Host | Windows x86-64 |
| Sui CLI | `sui 1.84.2-fdbc1e0e2ed8` (official `mainnet-v1.84.2` release binary) |
| Repository HEAD | `2309cafb6bea3fcad04b123d72f774f95e216ad5` |
| Framework dependency | `e83d69069e4023cce4a2dcde2b9c74384418fee1` (from `Move.lock`) |
| Result | build: success (exit 0) · tests: **23 passed, 0 failed** (exit 0) |

Source files were not touched by this run. Their digests before and after match the frozen values:

```
715bddd7e7a6a5c134274d3f7edf889027536a817261d85973d077947d8b4f6c *sources/agent_identity.move
baa92994e12aacd017de78e8cdfa95052e6090b7f1679efc613a1943c9375d30 *sources/spending_policy.move
```

> This report supersedes `SPECIFICATION.md` §13.2 and `DELIVERY_CHECKLIST.md` §3.2, which recorded
> the state before any compiler was available (tests authored but never executed).

---

## 1. `sui --version`

```
sui 1.84.2-fdbc1e0e2ed8
```

## 2. `sui move build`

Command: `sui move build` — started `2026-11-30T15:45:51Z`, finished `2026-11-30T15:46:13Z`, exit 0.

```
[NOTE] Dependencies on Sui, MoveStdlib, Bridge, DeepBook, and SuiSystem are automatically added, but this feature is disabled for your package because you have explicitly included dependencies on Sui. Consider removing these dependencies from `Move.toml`.
INCLUDING DEPENDENCY MoveStdlib
INCLUDING DEPENDENCY Sui
BUILDING truslay_contracts
warning[WSL01011]: unnecessary `entry` on a `public` function
   ┌─ .\sources\agent_identity.move:49:12
   │
49 │     public entry fun register_agent(
   │            ^^^^^ `entry` on `public` is meaningless. In conjunction with `public`, `entry` adds no additional permissions or restrictions.
   │
   = `public` functions can be called from PTBs. `entry` can be used to allow non-`public` (private or `public(package)`) functions to be called from PTBs, although there will be additional restrictions on the input arguments to such functions.
   = This warning can be suppressed with '#[allow(lint(public_entry))]' applied to the 'module' or module member ('const', 'fun', or 'struct')
warning[WSL01011]: unnecessary `entry` on a `public` function
   ┌─ .\sources\agent_identity.move:77:12
   │
77 │     public entry fun revoke_agent(agent: &mut Agent, ctx: &TxContext) {
   │            ^^^^^ `entry` on `public` is meaningless. In conjunction with `public`, `entry` adds no additional permissions or restrictions.
   │
   = `public` functions can be called from PTBs. `entry` can be used to allow non-`public` (private or `public(package)`) functions to be called from PTBs, although there will be additional restrictions on the input arguments to such functions.
   = This warning can be suppressed with '#[allow(lint(public_entry))]' applied to the 'module' or module member ('const', 'fun', or 'struct')
warning[WSL01011]: unnecessary `entry` on a `public` function
   ┌─ .\sources\spending_policy.move:86:12
   │
86 │     public entry fun create_policy(
   │            ^^^^^ `entry` on `public` is meaningless. In conjunction with `public`, `entry` adds no additional permissions or restrictions.
   │
   = `public` functions can be called from PTBs. `entry` can be used to allow non-`public` (private or `public(package)`) functions to be called from PTBs, although there will be additional restrictions on the input arguments to such functions.
   = This warning can be suppressed with '#[allow(lint(public_entry))]' applied to the 'module' or module member ('const', 'fun', or 'struct')
warning[WC04037]: deprecated usage
    ┌─ .\sources\spending_policy.move:103:41
    │
103 │             allowed_recipients: vector::empty<vector<u8>>(),
    │                                         ^^^^^ The function 'std::vector::empty' is deprecated: Use `vector[]` literal instead
    │
    = This warning can be suppressed with '#[allow(deprecated_usage)]' applied to the 'module' or module member ('const', 'fun', or 'struct')
warning[WSL01011]: unnecessary `entry` on a `public` function
    ┌─ .\sources\spending_policy.move:120:12
    │
120 │     public entry fun add_recipient(
    │            ^^^^^ `entry` on `public` is meaningless. In conjunction with `public`, `entry` adds no additional permissions or restrictions.
    │
    = `public` functions can be called from PTBs. `entry` can be used to allow non-`public` (private or `public(package)`) functions to be called from PTBs, although there will be additional restrictions on the input arguments to such functions.
    = This warning can be suppressed with '#[allow(lint(public_entry))]' applied to the 'module' or module member ('const', 'fun', or 'struct')
warning[WSL01011]: unnecessary `entry` on a `public` function
    ┌─ .\sources\spending_policy.move:145:12
    │
145 │     public entry fun evaluate_transfer(
    │            ^^^^^ `entry` on `public` is meaningless. In conjunction with `public`, `entry` adds no additional permissions or restrictions.
    │
    = `public` functions can be called from PTBs. `entry` can be used to allow non-`public` (private or `public(package)`) functions to be called from PTBs, although there will be additional restrictions on the input arguments to such functions.
    = This warning can be suppressed with '#[allow(lint(public_entry))]' applied to the 'module' or module member ('const', 'fun', or 'struct')
Please report feedback on the linter warnings at https://forums.sui.io
```

**Reading of the warnings.** All seven are linter findings on the frozen source, not errors; the
build succeeded. They are style, not behaviour: `public entry` is redundant when the function is
already `public`, and `vector::empty<vector<u8>>()` has a `vector[]` literal equivalent. Nothing
here was fixed, because `sources/` is frozen at `2309caf`.

## 3. `sui move test`

Command: `sui move test` — ran immediately after the build, finished `2026-11-30T15:46:42Z`, exit 0.
The command re-runs the package build first, so the same seven linter warnings are printed above
the test results; they are omitted here and shown in full in §2.

```
Running Move unit tests
[ PASS    ] truslay_contracts::boundary_tests::add_recipient_rejects_empty_identifier
[ PASS    ] truslay_contracts::boundary_tests::duplicate_recipient_is_ignored
[ PASS    ] truslay_contracts::boundary_tests::empty_allowlist_denies_every_recipient
[ PASS    ] truslay_contracts::boundary_tests::revoke_is_idempotent
[ PASS    ] truslay_contracts::boundary_tests::window_does_not_reset_one_ms_before_24h
[ PASS    ] truslay_contracts::spending_policy_tests::add_recipient_by_non_owner_aborts
[ PASS    ] truslay_contracts::spending_policy_tests::agent_id_mismatch_aborts
[ PASS    ] truslay_contracts::spending_policy_tests::arithmetic_overflow_aborts
[ PASS    ] truslay_contracts::spending_policy_tests::daily_budget_exceeded_on_second_transfer_aborts
[ PASS    ] truslay_contracts::spending_policy_tests::daily_window_resets_after_24h
[ PASS    ] truslay_contracts::agent_identity_tests::assert_active_aborts_for_revoked_agent
[ PASS    ] truslay_contracts::spending_policy_tests::empty_recipient_aborts
[ PASS    ] truslay_contracts::agent_identity_tests::register_agent_creates_active_agent
[ PASS    ] truslay_contracts::agent_identity_tests::register_agent_rejects_empty_api_key_hash
[ PASS    ] truslay_contracts::agent_identity_tests::register_agent_rejects_foreign_owner
[ PASS    ] truslay_contracts::spending_policy_tests::exact_limits_are_allowed
[ PASS    ] truslay_contracts::agent_identity_tests::revoke_agent_by_non_owner_aborts
[ PASS    ] truslay_contracts::agent_identity_tests::revoke_agent_deactivates_agent
[ PASS    ] truslay_contracts::spending_policy_tests::happy_path_transfer_is_approved
[ PASS    ] truslay_contracts::spending_policy_tests::known_gap_revoked_agent_does_not_block_approval
[ PASS    ] truslay_contracts::spending_policy_tests::per_tx_limit_exceeded_aborts
[ PASS    ] truslay_contracts::spending_policy_tests::recipient_not_whitelisted_aborts
[ PASS    ] truslay_contracts::spending_policy_tests::zero_amount_aborts
Test result: OK. Total tests: 23; passed: 23; failed: 0
```

Test order is not stable across runs: the Sui runner executes test functions in parallel.

## 4. Changes made to the test files (never to `sources/`)

The suites as previously delivered were written against the framework API by inspection and had
never been compiled. On the first real run against Sui 1.84.2 the package build failed with 25
occurrences of:

```
error[EC06001]: unused value without 'drop'
```

Every one is the same cause: a `#[expected_failure]` test ends by aborting, so the `Scenario`,
`Agent`, `SpendingPolicy` and `Clock` values it created are still live on the static path. The
compiler requires them to be consumed. The fix is confined to `tests/`:

- each deliberate-abort test now ends with an unreachable cleanup call that consumes those values
  (`ts::return_to_sender` + `clock::destroy_for_testing` + `scenario.end()`, factored into a
  `cleanup` helper in `spending_policy_tests.move` and `boundary_tests.move`);
- `vector::empty<u8>()` was replaced by `vector[]`, the non-deprecated literal.

No assertion, abort code or test expectation was changed, and no source file was touched: after the
fix, `sha256sum sources/*.move` still returns the two digests in the header of this report.

## 5. What this report does not cover

- **Events are not asserted by the tests.** `sui::test_scenario` does not expose an event store to
  Move unit tests, so `AgentRegistered`, `AgentRevoked`, `PolicyCreated`, `RecipientAdded` and
  `TransferApproved` are verified by source inspection only (`SPECIFICATION.md` §1.4 and §2.4).
- **No fuzzing, property testing or gas metering.** The invariants in `SPECIFICATION.md` §4 are
  argued by inspection and by the tests above; gas cost and allowlist growth are not measured.
- **No published package to test against.** `truslay_contracts` is `0x0`; there is no deployment,
  so nothing here exercises a live object, a real `Clock` (`0x6`) or a coin transfer.

See [`COVERAGE_MATRIX.md`](COVERAGE_MATRIX.md) for the edge case behind every test and for the
justification of each gap.
