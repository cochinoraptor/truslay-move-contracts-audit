// Test-only module: boundary and fail-closed cases that the per-module suites do not cover.
// Run with: sui move test
#[test_only]
module truslay_contracts::boundary_tests;

use sui::clock::{Self, Clock};
use sui::object::{Self, ID};
use sui::test_scenario::{Self as ts, Scenario};
use truslay_contracts::agent_identity::{Self, Agent};
use truslay_contracts::spending_policy::{Self, SpendingPolicy};

const OWNER: address = @0xA11CE;
const RECIPIENT: vector<u8> = b"recipient-one";
const API_KEY_HASH: vector<u8> = b"api-key-hash";
/// Mirror of `spending_policy::MS_PER_DAY` (module constants are private).
const MS_PER_DAY: u64 = 86_400_000;

// Abort codes asserted below mirror the module constants:
//   E_DAILY_BUDGET_EXCEEDED=3 E_RECIPIENT_NOT_ALLOWED=4 E_INVALID_RECIPIENT=6

// ===== Helpers =====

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

/// Registers an agent and creates a policy owned by `OWNER`, leaving the allowlist empty.
/// Ends in transaction 1 with the policy owned by `OWNER` and the clock at t = 0.
fun setup_empty_allowlist(max_per_tx: u64, daily_budget: u64): (Scenario, Clock, ID) {
    let mut scenario = ts::begin(OWNER);
    let clock = clock::create_for_testing(scenario.ctx());

    agent_identity::register_agent(OWNER, API_KEY_HASH, scenario.ctx());

    scenario.next_tx(OWNER);
    let agent_id = {
        let agent = ts::take_from_sender<Agent>(&scenario);
        let id = object::id(&agent);
        ts::return_to_sender(&scenario, agent);
        id
    };
    spending_policy::create_policy(agent_id, max_per_tx, daily_budget, &clock, scenario.ctx());

    (scenario, clock, agent_id)
}

// ===== Fail-closed whitelist =====

#[test]
#[expected_failure(abort_code = 4, location = truslay_contracts::spending_policy)]
fun empty_allowlist_denies_every_recipient() {
    // A policy with no allowlist entries must reject any recipient, including a valid
    // non-empty one: the default state is deny, not allow-all.
    let (mut scenario, clock, agent_id) = setup_empty_allowlist(1_000, 5_000);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, RECIPIENT, 100, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

#[test]
fun duplicate_recipient_is_ignored() {
    // Adding the same recipient twice must be a no-op, and the recipient must still be
    // approved exactly once against the budget.
    let (mut scenario, clock, agent_id) = setup_empty_allowlist(1_000, 5_000);

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::add_recipient(&mut policy, RECIPIENT, scenario.ctx());
        spending_policy::add_recipient(&mut policy, RECIPIENT, scenario.ctx());
        ts::return_to_sender(&scenario, policy);
    };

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
#[expected_failure(abort_code = 6, location = truslay_contracts::spending_policy)]
fun add_recipient_rejects_empty_identifier() {
    // The whitelist must not accept an empty recipient identifier (E_INVALID_RECIPIENT).
    let (mut scenario, clock, _agent_id) = setup_empty_allowlist(1_000, 5_000);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::add_recipient(&mut policy, vector[], scenario.ctx());

    cleanup(scenario, policy, clock);
}

// ===== Daily window boundary =====

#[test]
#[expected_failure(abort_code = 3, location = truslay_contracts::spending_policy)]
fun window_does_not_reset_one_ms_before_24h() {
    // Policy created at t = 0 and fully spent. At 24h - 1ms the window must NOT have
    // reset, so a single extra unit still exceeds the daily budget.
    let (mut scenario, mut clock, agent_id) = setup_empty_allowlist(1_000, 1_000);

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::add_recipient(&mut policy, RECIPIENT, scenario.ctx());
        ts::return_to_sender(&scenario, policy);
    };

    scenario.next_tx(OWNER);
    {
        let mut policy = take_policy(&scenario);
        spending_policy::evaluate_transfer(
            &mut policy, agent_id, RECIPIENT, 1_000, &clock, scenario.ctx()
        );
        ts::return_to_sender(&scenario, policy);
    };

    clock::set_for_testing(&mut clock, MS_PER_DAY - 1);

    scenario.next_tx(OWNER);
    let mut policy = take_policy(&scenario);
    spending_policy::evaluate_transfer(
        &mut policy, agent_id, RECIPIENT, 1, &clock, scenario.ctx()
    );

    cleanup(scenario, policy, clock);
}

// ===== Identity lifecycle =====

#[test]
fun revoke_is_idempotent() {
    // Revoking an already revoked agent must not abort and must keep it inactive.
    let mut scenario = ts::begin(OWNER);
    agent_identity::register_agent(OWNER, API_KEY_HASH, scenario.ctx());

    scenario.next_tx(OWNER);
    {
        let mut agent = ts::take_from_sender<Agent>(&scenario);
        agent_identity::revoke_agent(&mut agent, scenario.ctx());
        agent_identity::revoke_agent(&mut agent, scenario.ctx());

        assert!(!agent_identity::active(&agent), 1);
        assert!(!agent_identity::verify_agent(&agent), 2);
        assert!(agent_identity::owner(&agent) == OWNER, 3);

        ts::return_to_sender(&scenario, agent);
    };

    scenario.end();
}
