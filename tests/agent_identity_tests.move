#[test_only]
module agent_firewall::agent_identity_tests {
    use std::string;
    use sui::clock;
    use sui::test_scenario::{Self, Scenario};
    use agent_firewall::agent_identity::{
        Self, AdminCap, AgentIdentity, AgentRegistry,
    };

    const PUBLISHER: address = @0xC0FFEE;
    const USER: address = @0xA11CE;
    const STRANGER: address = @0xBAD;
    const RECIPIENT: address = @0xB0B;

    // Abort codes mirror the module constants (module-private, so numeric here):
    //   EAgentRevoked=2 EMetadataTooLong=3 EInvalidAgent=4 ENotOwner=5
    //   ERegistryOverflow=6 ENotAuthorized=7 (code 1 unused: ENotAdmin removed in TRSLSCA-6)

    /// The runner does not execute `init` (DECISIONS.md D9): build the shared
    /// registry and hand the cap to PUBLISHER, then open a tx where PUBLISHER owns it.
    fun setup(scenario: &mut Scenario) {
        agent_identity::share_registry_for_testing(scenario.ctx());
        let admin = agent_identity::mint_admin_for_testing(scenario.ctx());
        sui::transfer::public_transfer(admin, PUBLISHER);
        scenario.next_tx(PUBLISHER);
    }

    fun register(scenario: &mut Scenario, agent: address): u64 {
        let mut registry: AgentRegistry = scenario.take_shared();
        let clock = clock::create_for_testing(scenario.ctx());
        let id = agent_identity::register_agent(
            &mut registry,
            agent,
            string::utf8(b"https://example.com/agent.json"),
            &clock,
            scenario.ctx(),
        );
        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        // Fresh tx with the same sender: the identity shared above is reachable
        // only from the next transaction.
        let sender = scenario.ctx().sender();
        scenario.next_tx(sender);
        id
    }

    fun take_identity(scenario: &Scenario): AgentIdentity {
        scenario.take_shared()
    }

    // ===== Registration =====

    /// Ids are assigned sequentially from 1 and the registry counter grows.
    #[test]
    fun register_assigns_sequential_ids() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let id1 = register(&mut scenario, user_agent());
        let id2 = register(&mut scenario, user_agent());
        assert!(id1 == 1, 100);
        assert!(id2 == 2, 101);
        {
            let registry: AgentRegistry = scenario.take_shared();
            assert!(agent_identity::total_agents(&registry) == 2, 102);
            test_scenario::return_shared(registry);
        };
        scenario.end();
    }

    /// The identity records owner, operational agent and a zero reputation.
    #[test]
    fun identity_has_owner_and_metadata() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        let identity = take_identity(&scenario);
        assert!(agent_identity::owner_of(&identity) == PUBLISHER, 110);
        assert!(agent_identity::agent_of(&identity) == user_agent(), 111);
        assert!(agent_identity::reputation(&identity) == 0, 112);
        assert!(agent_identity::verify_agent(&identity), 113);
        assert!(agent_identity::is_revoked(&identity) == false, 114);
        test_scenario::return_shared(identity);
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 4, location = agent_firewall::agent_identity)]
    fun register_rejects_zero_agent_address() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, @0x0);
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 3, location = agent_firewall::agent_identity)]
    fun register_rejects_empty_metadata() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let mut registry: AgentRegistry = scenario.take_shared();
        let clock = clock::create_for_testing(scenario.ctx());
        let _id = agent_identity::register_agent(
            &mut registry, PUBLISHER, string::utf8(b""), &clock, scenario.ctx(),
        );
        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        scenario.end();
    }

    // ===== Metadata =====

    #[test]
    fun update_metadata_rotates_uri() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::update_metadata(
                &admin, &mut identity, string::utf8(b"ipfs://rotated"), &clock,
            );
            clock::destroy_for_testing(clock);
            assert!(
                agent_identity::metadata_uri(&identity) == string::utf8(b"ipfs://rotated"),
                120,
            );
            test_scenario::return_shared(identity);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    // ===== Actions / reputation =====

    /// record_action bumps reputation while the identity is active.
    #[test]
    fun record_action_builds_reputation() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::record_action(
                &mut identity,
                string::utf8(b"payment"),
                29_990_000,
                RECIPIENT,
                &clock,
                scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            assert!(agent_identity::reputation(&identity) == 1, 130);
            test_scenario::return_shared(identity);
        };
        scenario.end();
    }

    /// PATCHED BEHAVIOUR: penalize now requires the AdminCap, so an address
    /// argument can no longer be spoofed to impersonate the admin.
    #[test]
    fun governor_penalizes_via_cap() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::record_action(
                &mut identity,
                string::utf8(b"payment"),
                1,
                RECIPIENT,
                &clock,
                scenario.ctx(),
            );
            agent_identity::penalize(&admin, &mut identity, 1, &clock);
            clock::destroy_for_testing(clock);
            assert!(agent_identity::reputation(&identity) == 0, 131);
            test_scenario::return_shared(identity);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    /// Reputation floors at zero.
    #[test]
    fun penalize_floors_at_zero() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::penalize(&admin, &mut identity, 10, &clock);
            clock::destroy_for_testing(clock);
            assert!(agent_identity::reputation(&identity) == 0, 132);
            test_scenario::return_shared(identity);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    // ===== Kill switch =====

    /// Revocation flips the flag and is idempotent (a retried incident-response
    /// transaction must not abort).
    #[test]
    fun revoke_is_idempotent() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            clock::destroy_for_testing(clock);
            assert!(agent_identity::is_revoked(&identity), 140);
            assert!(agent_identity::verify_agent(&identity) == false, 141);
            test_scenario::return_shared(identity);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun assert_active_aborts_after_revoke() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            clock::destroy_for_testing(clock);
            // Kill switch: must abort with EAgentRevoked.
            agent_identity::assert_active(&identity);
            test_scenario::return_shared(identity);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun record_action_aborts_after_revoke() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            agent_identity::record_action(
                &mut identity,
                string::utf8(b"payment"),
                1,
                RECIPIENT,
                &clock,
                scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    /// Revocation is terminal: metadata cannot be rewritten afterwards.
    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun update_metadata_aborts_after_revoke() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            agent_identity::update_metadata(
                &admin, &mut identity, string::utf8(b"ipfs://late"), &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    /// A stranger cannot use the owner path.
    #[test]
    #[expected_failure(abort_code = 5, location = agent_firewall::agent_identity)]
    fun revoke_as_owner_rejects_stranger() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        scenario.next_tx(STRANGER);
        {
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent_as_owner(&mut identity, &clock, scenario.ctx());
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-5 record_action auth =====

    /// REGRESSION TRSLSCA-5: a stranger can pass the shared identity object but
    /// may not record an action and inflate the reputation.
    #[test]
    #[expected_failure(abort_code = 7, location = agent_firewall::agent_identity)]
    fun record_action_rejects_stranger() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        scenario.next_tx(STRANGER);
        {
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::record_action(
                &mut identity,
                string::utf8(b"payment"),
                1,
                RECIPIENT,
                &clock,
                scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
        };
        scenario.end();
    }

    /// The operational agent is still allowed to record its own actions.
    #[test]
    fun record_action_allows_agent() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        scenario.next_tx(USER);
        {
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::record_action(
                &mut identity,
                string::utf8(b"payment"),
                7,
                RECIPIENT,
                &clock,
                scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            assert!(agent_identity::reputation(&identity) == 1, 150);
            test_scenario::return_shared(identity);
        };
        scenario.end();
    }

    /// TRSLSCA-5: the registered owner (the `register_agent` sender) may also
    /// record an action on its own identity.
    #[test]
    fun record_action_allows_owner() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        setup(&mut scenario);
        let _id = register(&mut scenario, user_agent());
        // PUBLISHER is the `owner` recorded at registration.
        scenario.next_tx(PUBLISHER);
        {
            let mut identity = take_identity(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::record_action(
                &mut identity,
                string::utf8(b"payment"),
                7,
                RECIPIENT,
                &clock,
                scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            assert!(agent_identity::reputation(&identity) == 1, 151);
            test_scenario::return_shared(identity);
        };
        scenario.end();
    }

    fun user_agent(): address { USER }
}
