// Test-only module: unit tests for `truslay_contracts::agent_identity`.
// Run with: sui move test
#[test_only]
module truslay_contracts::agent_identity_tests;

use std::vector;
use sui::test_scenario::{Self as ts};
use truslay_contracts::agent_identity::{Self, Agent};

const OWNER: address = @0xA11CE;
const STRANGER: address = @0xBAD;
/// 12 bytes: "api-key-hash".
const API_KEY_HASH: vector<u8> = b"api-key-hash";
const API_KEY_HASH_LEN: u64 = 12;

// Abort codes asserted below mirror the module constants:
//   E_UNAUTHORIZED=0 E_AGENT_INACTIVE=1 E_INVALID_API_KEY_HASH=2

#[test]
fun register_agent_creates_active_agent() {
    let mut scenario = ts::begin(OWNER);
    agent_identity::register_agent(OWNER, API_KEY_HASH, scenario.ctx());

    scenario.next_tx(OWNER);
    {
        let agent = ts::take_from_sender<Agent>(&scenario);

        assert!(agent_identity::owner(&agent) == OWNER, 1);
        assert!(agent_identity::active(&agent), 2);
        assert!(agent_identity::verify_agent(&agent), 3);
        assert!(
            vector::length(agent_identity::api_key_hash(&agent)) == API_KEY_HASH_LEN, 4
        );
        // Guard must not abort for an active agent.
        agent_identity::assert_active(&agent);

        ts::return_to_sender(&scenario, agent);
    };

    scenario.end();
}

#[test]
#[expected_failure(abort_code = 0, location = truslay_contracts::agent_identity)]
fun register_agent_rejects_foreign_owner() {
    // Registering an agent on behalf of another address must fail (E_UNAUTHORIZED).
    let mut scenario = ts::begin(OWNER);
    agent_identity::register_agent(STRANGER, API_KEY_HASH, scenario.ctx());
    scenario.end();
}

#[test]
#[expected_failure(abort_code = 2, location = truslay_contracts::agent_identity)]
fun register_agent_rejects_empty_api_key_hash() {
    let mut scenario = ts::begin(OWNER);
    agent_identity::register_agent(OWNER, vector[], scenario.ctx());
    scenario.end();
}

#[test]
fun revoke_agent_deactivates_agent() {
    let mut scenario = ts::begin(OWNER);
    agent_identity::register_agent(OWNER, API_KEY_HASH, scenario.ctx());

    scenario.next_tx(OWNER);
    {
        let mut agent = ts::take_from_sender<Agent>(&scenario);
        assert!(agent_identity::active(&agent), 1);

        agent_identity::revoke_agent(&mut agent, scenario.ctx());

        assert!(!agent_identity::active(&agent), 2);
        assert!(!agent_identity::verify_agent(&agent), 3);
        // Identity is retained after revocation.
        assert!(agent_identity::owner(&agent) == OWNER, 4);
        assert!(
            vector::length(agent_identity::api_key_hash(&agent)) == API_KEY_HASH_LEN, 5
        );

        ts::return_to_sender(&scenario, agent);
    };

    scenario.end();
}

#[test]
#[expected_failure(abort_code = 0, location = truslay_contracts::agent_identity)]
fun revoke_agent_by_non_owner_aborts() {
    let mut scenario = ts::begin(OWNER);
    agent_identity::register_agent(OWNER, API_KEY_HASH, scenario.ctx());

    scenario.next_tx(OWNER);
    // Object is taken while `OWNER` is the sender, then revoked under `STRANGER`'s tx.
    let mut agent = ts::take_from_sender<Agent>(&scenario);
    scenario.next_tx(STRANGER);
    agent_identity::revoke_agent(&mut agent, scenario.ctx());

    // Unreachable: the abort above ends the test. Present so that the non-`drop`
    // values (`Scenario`, `Agent`) are consumed on the static path.
    ts::return_to_sender(&scenario, agent);
    scenario.end();
}

#[test]
#[expected_failure(abort_code = 1, location = truslay_contracts::agent_identity)]
fun assert_active_aborts_for_revoked_agent() {
    let mut scenario = ts::begin(OWNER);
    agent_identity::register_agent(OWNER, API_KEY_HASH, scenario.ctx());

    scenario.next_tx(OWNER);
    let mut agent = ts::take_from_sender<Agent>(&scenario);
    agent_identity::revoke_agent(&mut agent, scenario.ctx());
    agent_identity::assert_active(&agent);

    // Unreachable: `assert_active` aborts for a revoked agent.
    ts::return_to_sender(&scenario, agent);
    scenario.end();
}
