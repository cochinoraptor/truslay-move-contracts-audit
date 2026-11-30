# Coverage Matrix — Edge Cases vs Tests

Every security-relevant edge case in the two audited modules, the test that exercises it, or the
justification for why it cannot be exercised by a Move unit test. Test names are the exact
functions in `tests/`; results are in [`TEST_REPORT.md`](TEST_REPORT.md).

Frozen source: `2309cafb6bea3fcad04b123d72f774f95e216ad5`. Reference run: Sui 1.84.2, 23 tests
passed, 0 failed.

## 1. Spending policy

| # | Edge case | Expected behaviour | Coverage | Test |
|---|---|---|---|---|
| 1 | Transfer within both limits | Approved, `daily_spent_usdc` increases by the amount | Tested | `happy_path_transfer_is_approved` |
| 2 | Amount exactly equal to `max_per_tx_usdc` and `daily_budget_usdc` | Accepted (bounds are inclusive) | Tested | `exact_limits_are_allowed` |
| 3 | Amount one unit above `max_per_tx_usdc` | Abort `E_MAX_PER_TX_EXCEEDED` (2) | Tested | `per_tx_limit_exceeded_aborts` |
| 4 | Second transfer pushes the total above the daily budget | Abort `E_DAILY_BUDGET_EXCEEDED` (3); first transfer stays counted | Tested | `daily_budget_exceeded_on_second_transfer_aborts` |
| 5 | Exactly 24 h elapsed since the window anchor | Window resets, full budget available again, `last_reset_timestamp` moves to `now` | Tested | `daily_window_resets_after_24h` |
| 6 | One millisecond **before** 24 h | No reset; the spent amount still counts | Tested | `window_does_not_reset_one_ms_before_24h` |
| 7 | `u64` overflow of `daily_spent_usdc + amount` | Must not wrap. The `+` aborts with the VM `arithmetic_error` before the custom `E_ARITHMETIC_OVERFLOW` (7) guard runs | Tested, as the VM error | `arithmetic_overflow_aborts` |
| 8 | Custom overflow guard `E_ARITHMETIC_OVERFLOW` (7) itself | Never observable: unreachable by construction | Documented gap | INT-011; `SPECIFICATION.md` §12 item 5. The test asserts the VM error, because the guard is dead code |
| 9 | Zero amount | Abort `E_INVALID_AMOUNT` (5) | Tested | `zero_amount_aborts` |
| 10 | Empty recipient identifier | Abort `E_INVALID_RECIPIENT` (6) | Tested | `empty_recipient_aborts` |
| 11 | Recipient not in the allowlist (wallet redirect attempt) | Abort `E_RECIPIENT_NOT_ALLOWED` (4) | Tested | `recipient_not_whitelisted_aborts` |
| 12 | Empty allowlist (default state) | **Fail closed**: every recipient is denied | Tested | `empty_allowlist_denies_every_recipient` |
| 13 | Adding the same recipient twice | No-op; no duplicate entry; approvals unaffected | Tested | `duplicate_recipient_is_ignored` |
| 14 | `add_recipient` with an empty identifier | Abort `E_INVALID_RECIPIENT` (6) | Tested | `add_recipient_rejects_empty_identifier` |
| 15 | `add_recipient` called by a non-owner | Abort `E_UNAUTHORIZED` (0) | Tested | `add_recipient_by_non_owner_aborts` |
| 16 | `evaluate_transfer` for a foreign `agent_id` | Abort `E_AGENT_MISMATCH` (1) — one agent's policy cannot authorise another agent | Tested | `agent_id_mismatch_aborts` |
| 17 | `create_policy` with `max_per_tx_usdc == 0`, or budget below the per-tx limit | Accepted: the constructor validates nothing | Documented gap | INT-010; `SPECIFICATION.md` §12 item 6. Deliberately not asserted so the test suite does not bless the current behaviour |
| 18 | Allowlist growth without removal (gas griefing / permanent DoS) | Unbounded `vector` scan on every approval | Documented gap | INT-008. Unit tests run without gas metering, so cost cannot be asserted here |
| 19 | `last_reset_timestamp + MS_PER_DAY` overflow | Unchecked addition, unreachable in practice (~584 million years of clock time) | Documented gap | INT-012; `SPECIFICATION.md` §12 item 8. Not reachable through `Clock` in a test |

## 2. Agent identity

| # | Edge case | Expected behaviour | Coverage | Test |
|---|---|---|---|---|
| 20 | Registration by the owner | Active agent, non-empty hash retained, owner recorded | Tested | `register_agent_creates_active_agent` |
| 21 | Registering an agent for a different address | Abort `E_UNAUTHORIZED` (0) | Tested | `register_agent_rejects_foreign_owner` |
| 22 | Registration with an empty `api_key_hash` | Abort `E_INVALID_API_KEY_HASH` (2) | Tested | `register_agent_rejects_empty_api_key_hash` |
| 23 | Owner revokes the agent | `active = false`, identity and hash retained | Tested | `revoke_agent_deactivates_agent` |
| 24 | Revocation by a non-owner | Abort `E_UNAUTHORIZED` (0) | Tested | `revoke_agent_by_non_owner_aborts` |
| 25 | Revoking an already revoked agent | No abort; stays inactive | Tested | `revoke_is_idempotent` |
| 26 | `assert_active` on a revoked agent | Abort `E_AGENT_INACTIVE` (1) | Tested | `assert_active_aborts_for_revoked_agent` |
| 27 | **Revoked agent still obtains a transfer approval** | Should be blocked, but `evaluate_transfer` never sees the `Agent` | Tested **as the current behaviour** | `known_gap_revoked_agent_does_not_block_approval`. INT-001. Invert this test to `#[expected_failure]` once the revocation check is enforced |
| 28 | `api_key_hash` collision or reuse across agents | Accepted; the hash is neither unique nor checked | Documented gap | INT-009. There is no uniqueness constraint to test |
| 29 | Reactivation of a revoked agent | No such path exists | Documented gap | INT-013 |
| 30 | Identity object and its `owner` field diverging (transfer of the object) | `store` + `public_transfer` allow the object to move; the field does not follow | Documented gap | INT-005. Not expressible through `test_scenario` without simulating an outside transfer |

## 3. Classes that do not apply to this codebase

| Class | Verdict | Justification |
|---|---|---|
| **Reentrancy** | **N/A** | Move has no external calls, no dynamic dispatch, no fallback or callback into untrusted code, and no coin transfers in these modules. An attacker cannot regain control inside `evaluate_transfer`. A PTB can compose calls, but each transaction is atomic and cannot interleave inside one another. INT-002 (approval not bound to payment) is the closest relative, and it is an ordering weakness across transactions, not reentrancy. |
| **Signature replay** | **N/A** | Neither module verifies a signature, nonce or digest: transaction authenticity is Sui's own ed25519 scheme with its built-in replay protection. The off-chain API key is represented only by an opaque hash that is stored and never checked (`SPECIFICATION.md` §12 item 9), so there is no custom scheme to replay. A future on-chain key verification would need its own nonce design. |
| **Integer overflow / underflow** | **Covered by tests** | All arithmetic is `u64`: `daily_spent_usdc + amount` (case 7, tested), `last_reset_timestamp + MS_PER_DAY` (case 19, documented as unreachable), and the `while (i < len)` counter in `contains_recipient` (bounded by the vector length, no subtraction). Move aborts on overflow instead of wrapping. |
| **Access control bypass** | **Covered by tests** | Cases 15, 16, 21, 24. Note the asymmetry, by design of the code: `register_agent`, `revoke_agent` and `add_recipient` check the sender, while `evaluate_transfer` checks nothing and relies on object ownership (INT-004). |
| **Denial of service by unbounded work** | **Documented gap** | Case 18. Requires gas measurement outside a unit test. |
| **Precision / decimals** | **N/A in scope** | Amounts are integers in USDC base units as defined by the integrator; the modules perform no decimal scaling (`BUSINESS_LOGIC.md` §6.3). |

## 4. Event coverage

| Event | Coverage | Why |
|---|---|---|
| `AgentRegistered`, `AgentRevoked`, `PolicyCreated`, `RecipientAdded`, `TransferApproved` | **Not asserted in tests** | `sui::test_scenario` gives a Move test no access to the event store, so an emitted event cannot be inspected from a unit test. The emitter sites and every field are verified by inspection against `SPECIFICATION.md` §1.4 and §2.4. Asserting events would require an integration test against a running node, which this package does not include. |

## 5. Summary

- **23 of the 30 behaviour cases** in §1 and §2 are executed by the suite: one test function per
  case, 23 in total.
- **7 are documented gaps**: cases 8, 17, 18 and 19, where the current behaviour is itself the
  finding, plus cases 28-30, which no test can express without inventing a function that does not
  exist yet.
- **Reentrancy and signature replay do not apply** to a package with no external calls, no dynamic
  dispatch and no signature verification.
- The suite is deliberately honest about one known weakness: case 27 asserts the *current*,
  incorrect behaviour so that the regression is visible and the test flips when the fix lands.
