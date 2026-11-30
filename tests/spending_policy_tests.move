// Test-only module: unit tests for `truslay_contracts::spending_policy`.
// Run with: sui move test
#[test_only]
module truslay_contracts::spending_policy_tests;

use std::vector;
use sui::clock::{Self, Clock};
use sui::object::{Self, ID};
use sui::test_scenario::{Self as ts, Scenario};
use truslay_contracts::agent_identity::{Self, Agent};
use truslay_contracts::spending_policy::{Self, SpendingPolicy};

/// Policy owner / agent owner used by most tests.
const OWNER: address = @0xA11CE;
/// Whitelisted recipient identifier.
const RECIPIENT: vector<u8> = b"recipient-one";
/// Recipient identifier that is never added to the whitelist.
const FOREIGN_RECIPIENT: vector<u8> = b"recipient-foreign";
const API_KEY_HASH: vector<u8> = b"api-key-hash";
const MAX_U64: u64 = 0xFFFF_FFFF_FFFF_FFFF;

// Abort codes asserted below mirror the module constants. Move constants are module-private,
// so the numeric value is used with `location` pinned to the emitting module:
//   spending_policy: E_UNAUTHORIZED=0 E_AGENT_MISMATCH=1 E_MAX_PER_TX_EXCEEDED=2
//                    E_DAILY_BUDGET_EXCEEDED=3 E_RECIPIENT_NOT_ALLOWED=4 E_INVALID_AMOUNT=5
//                    E_INVALID_RECIPIENT=6 E_ARITHMETIC_OVERFLOW=7

// ===== Helpers =====

/// Registers an active agent, creates a policy for it and whitelists `RECIPIENT`.
/// Leaves the scenario in transaction 2 with the policy owned by `OWNER`.
fun setup(max_per_tx: u64, daily_budget: u64): (Scenario, Clock, ID) {
    let mut scenario = ts::begin(OWNER);
    let clock = clock::create_for_testing(scenario.ctx());

    // txn 0: create the agent identity.
    agent_identity::register_agent(OWNER, API_KEY_HASH, scenario.ctx());

    // txn 1: read the agent id and create the policy bound to it.
    scenario.next_tx(OWNER);
    let agent_id = {
        let agent = ts::take_from_sender<Agent>(&scenario);
        let id = object::id(&agent);
        ts::return_to_sender(&scenario, agent);
        id
    };
    spending_policy::create_policy(agent_id, max_per_tx, daily_budget, &clock, scenario.ctx());

    // txn 2: whitelist one recipient.
    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::add_recipient(&mut policy, RECIPIENT, scenario.ctx());
        ts::return_to_sender(&scenario, policy);
    };

    (scenario, clock, agent_id)
}

fun take_policy(scenario: &Scenario): SpendingPolicy {
    ts::take_from_sender<SpendingPolicy>(scenario)
}

/// Drops the values a `#[test]` must consume on its static path. Tests that abort on
/// purpose never reach this call; it exists only to satisfy the "unused value without
/// 'drop'" check for `Scenario`, `SpendingPolicy` and `Clock`.
fun cleanup(scenario: Scenario, policy: SpendingPolicy, clock: Clock) {
    ts::return_to_sender(&scenario, policy);
    clock::destroy_for_testing(clock);
    scenario.end();
}

// ===== Happy path =====

#[test]
fun happy_path_transfer_is_approved() {
    let (mut scenario, clock, agent_id) = setup(1_000, 5_000);

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        assert!(spending_policy::daily_spent_usdc(&policy) == 0, 0);

        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, 250, &clock, scenario.ctx()
        );

        assert!(spending_policy::daily_spent_usdc(&policy) == 250, 1);
        assert!(spending_policy::max_per_tx_usdc(&policy) == 1_000, 2);
        assert!(spending_policy::daily_budget_usdc(&policy) == 5_000, 3);
        assert!(spending_policy::agent_id(&policy) == agent_id, 4);
        assert!(spending_policy::owner(&policy) == OWNER, 5);

        ts::return_to_sender(&scenario, policy);
    };

    clock::destroy_for_testing(clock);
    scenario.end();
}

// ===== Boundary values =====

#[test]
fun exact_limits_are_allowed() {
    // amount == max_per_tx == daily_budget must be accepted (inclusive upper bounds).
    let (mut scenario, clock, agent_id) = setup(1_000, 1_000);

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, 1_000, &clock, scenario.ctx()
        );
        assert!(spending_policy::daily_spent_usdc(&policy) == 1_000, 1);
        ts::return_to_sender(&scenario, policy);
    };

    clock::destroy_for_testing(clock);
    scenario.end();
}

#[test]
#[expected_failure(abort_code = 2, location = truslay_contracts::spending_policy)]
fun per_tx_limit_exceeded_aborts() {
    // 1_001 > max_per_tx 1_000 => E_MAX_PER_TX_EXCEEDED.
    let (mut scenario, clock, agent_id) = setup(1_000, 5_000);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, RECIPIENT, 1_001, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

#[test]
#[expected_failure(abort_code = 3, location = truslay_contracts::spending_policy)]
fun daily_budget_exceeded_on_second_transfer_aborts() {
    // 1_000 passes, then 600 would total 1_600 > 1_500 => E_DAILY_BUDGET_EXCEEDED.
    let (mut scenario, clock, agent_id) = setup(1_000, 1_500);

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, 1_000, &clock, scenario.ctx()
        );
        assert!(spending_policy::daily_spent_usdc(&policy) == 1_000, 1);
        ts::return_to_sender(&scenario, policy);
    };

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, RECIPIENT, 600, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

#[test]
fun daily_window_resets_after_24h() {
    let (mut scenario, mut clock, agent_id) = setup(1_000, 1_000);
    let day_ms = 86_400_000;

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, 1_000, &clock, scenario.ctx()
        );
        assert!(spending_policy::daily_spent_usdc(&policy) == 1_000, 1);
        ts::return_to_sender(&scenario, policy);
    };

    clock::set_for_testing(&mut clock, day_ms);

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, 1_000, &clock, scenario.ctx()
        );
        // Budget was reset, so the full amount fits again.
        assert!(spending_policy::daily_spent_usdc(&policy) == 1_000, 2);
        assert!(spending_policy::last_reset_timestamp(&policy) == day_ms, 3);
        ts::return_to_sender(&scenario, policy);
    };

    clock::destroy_for_testing(clock);
    scenario.end();
}

// ===== Authorization / validation failures =====

#[test]
#[expected_failure(abort_code = 4, location = truslay_contracts::spending_policy)]
fun recipient_not_whitelisted_aborts() {
    // Wallet-to-wallet redirect attempt: the recipient is not in the allowlist.
    let (mut scenario, clock, agent_id) = setup(1_000, 5_000);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, FOREIGN_RECIPIENT, 100, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

#[test]
#[expected_failure(abort_code = 6, location = truslay_contracts::spending_policy)]
fun empty_recipient_aborts() {
    let (mut scenario, clock, agent_id) = setup(1_000, 5_000);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, vector[], 100, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

#[test]
#[expected_failure(abort_code = 5, location = truslay_contracts::spending_policy)]
fun zero_amount_aborts() {
    let (mut scenario, clock, agent_id) = setup(1_000, 5_000);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, RECIPIENT, 0, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

#[test]
#[expected_failure(abort_code = 1, location = truslay_contracts::spending_policy)]
fun agent_id_mismatch_aborts() {
    // A policy of one agent must not authorize another agent's transfers.
    let (mut scenario, clock, _agent_id) = setup(1_000, 5_000);
    let foreign_agent_id = object::id_from_address(@0xDEAD);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, foreign_agent_id, RECIPIENT, 100, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

#[test]
#[expected_failure(abort_code = 0, location = truslay_contracts::spending_policy)]
fun add_recipient_by_non_owner_aborts() {
    let (mut scenario, clock, _agent_id) = setup(1_000, 5_000);
    let attacker = @0xBAD;

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    // Taken while `OWNER` is the sender, then evaluated under `attacker`'s transaction.
    scenario.next_tx(attacker);
    spending_policy::add_recipient(&mut policy, b"attacker-wallet", scenario.ctx());

    ts::return_to_sender(&scenario, policy);
    clock::destroy_for_testing(clock);
    scenario.end();
}

// ===== Arithmetic / overflow =====

#[test]
#[expected_failure(arithmetic_error, location = truslay_contracts::spending_policy)]
fun arithmetic_overflow_aborts() {
    // Both limits are u64::MAX so the per-tx and daily checks pass on the first transfer.
    // The second transfer makes `daily_spent_usdc + amount` overflow: the Move `+` aborts
    // with the VM arithmetic error before the explicit E_ARITHMETIC_OVERFLOW guard is
    // reached (that guard is dead code in this version).
    let (mut scenario, clock, agent_id) = setup(MAX_U64, MAX_U64);

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, MAX_U64, &clock, scenario.ctx()
        );
        assert!(spending_policy::daily_spent_usdc(&policy) == MAX_U64, 1);
        ts::return_to_sender(&scenario, policy);
    };

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, RECIPIENT, MAX_U64, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

// ===== Documented known gap =====

#[test]
fun known_gap_revoked_agent_does_not_block_approval() {
    // Documents current behaviour: `evaluate_transfer` does not receive the `Agent`, so a
    // revoked agent still obtains policy approval. This test is expected to be inverted
    // (changed to `expected_failure`) once the revocation check is enforced on this path.
    let (mut scenario, clock, agent_id) = setup(1_000, 5_000);

    scenario.next_tx(OWNER);
    {
        let mut agent = ts::take_from_sender<Agent>(&scenario);
        agent_identity::revoke_agent(&mut agent, scenario.ctx());
        assert!(!agent_identity::active(&agent), 1);
        ts::return_to_sender(&scenario, agent);
    };

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, 100, &clock, scenario.ctx()
        );
        assert!(spending_policy::daily_spent_usdc(&policy) == 100, 2);
        ts::return_to_sender(&scenario, policy);
    };

    clock::destroy_for_testing(clock);
    scenario.end();
}
