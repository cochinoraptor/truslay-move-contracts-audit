#[test_only]
module agent_firewall::spending_policy_tests {
    use std::string;
    use sui::clock;
    use sui::sui::SUI;
    use sui::test_scenario::{Self, Scenario};
    use agent_firewall::agent_identity::{Self, AgentIdentity, AgentRegistry};
    use agent_firewall::spending_policy::{
        Self, AdminCap, ApprovalProof, SpendingPolicy,
    };

    const ADMIN: address = @0xC0FFEE;
    const AGENT: address = @0xA11CE;
    const OTHER: address = @0xBEEF;
    const RECIPIENT: address = @0xB0B;
    const FOREIGN: address = @0xDEAD;
    const MS_PER_DAY: u64 = 86_400_000;

    // Abort codes mirror the module constants (module-private, so numeric here):
    // spending_policy: ENotAgent=1 EExceedsPerTx=2 EExceedsDaily=3
    //   ERecipientNotAllowed=4 EPolicyPaused=5 EPolicyRevoked=6 EInvalidAmount=7
    //   EZeroAddress=8 ENotOwner=9 EProofExpired=10 EIdentityMismatch=11
    //   ETooManyRecipients=12 EIdentityNotBound=13 EValidityTooLong=14
    //   EIdentityRequired=15 ESpendOverflow=16 EIdentityOwnerMismatch=17
    //   EAlreadyBound=18 EPausedByAdmin=19
    // agent_identity: EAgentRevoked=2 ENotAuthorized=7

    // ===== Helpers =====

    /// Mints the cap, shares a policy for AGENT, and leaves ADMIN as the tx sender
    /// with the cap in its inventory.
    fun setup(scenario: &mut Scenario, max_per_tx: u64, max_daily: u64, whitelist: bool) {
        let admin = spending_policy::mint_admin_for_testing(scenario.ctx());
        let clock = clock::create_for_testing(scenario.ctx());
        spending_policy::share_policy_for_testing<SUI>(
            &admin, AGENT, max_per_tx, max_daily, whitelist, &clock, scenario.ctx(),
        );
        clock::destroy_for_testing(clock);
        sui::transfer::public_transfer(admin, ADMIN);
        scenario.next_tx(ADMIN);
    }

    /// setup + a shared identity for AGENT + policy/identity binding by ADMIN.
    /// Returns the identity's agent_id.
    fun setup_bound(scenario: &mut Scenario, max_per_tx: u64, max_daily: u64): u64 {
        setup(scenario, max_per_tx, max_daily, false);

        agent_identity::share_registry_for_testing(scenario.ctx());
        // A shared object is reachable only from the next transaction.
        scenario.next_tx(ADMIN);
        let mut registry: AgentRegistry = scenario.take_shared();
        let clock = clock::create_for_testing(scenario.ctx());
        let agent_id = agent_identity::register_agent(
            &mut registry,
            AGENT,
            string::utf8(b"ipfs://agent-metadata"),
            &clock,
            scenario.ctx(),
        );
        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);

        // Fresh tx: the identity created above is now in the shared pool.
        scenario.next_tx(ADMIN);

        let admin: AdminCap = scenario.take_from_sender();
        let mut policy: SpendingPolicy<SUI> = scenario.take_shared();
        {
            let identity: AgentIdentity = scenario.take_shared();
            spending_policy::bind_identity<SUI>(&admin, &mut policy, &identity, scenario.ctx());
            test_scenario::return_shared(identity);
        };
        assert!(spending_policy::identity_bound(&policy), 900);
        assert!(spending_policy::agent_identity_id(&policy) == agent_id, 901);
        test_scenario::return_shared(policy);
        scenario.return_to_sender(admin);
        // Objects returned above are reachable only from the next transaction.
        scenario.next_tx(ADMIN);
        agent_id
    }

    fun take_admin(scenario: &mut Scenario): AdminCap {
        scenario.take_from_sender()
    }

    /// The two modules each mint their own `AdminCap`, and they are distinct,
    /// incompatible types on purpose. `take_admin` above returns
    /// `spending_policy::AdminCap`; privileged `agent_identity` paths need the
    /// identity module's cap, built here with its test-only constructor because
    /// the test runner never executes `init`.
    fun take_identity_admin(scenario: &mut Scenario): agent_identity::AdminCap {
        agent_identity::mint_admin_for_testing(scenario.ctx())
    }

    fun take_policy(scenario: &Scenario): SpendingPolicy<SUI> {
        scenario.take_shared()
    }

    // ===== Atomic gate: happy path and limits =====

    /// Happy path: the gate debits the window and the lifetime counters.
    #[test]
    fun check_and_update_happy_path() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 40, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            assert!(spending_policy::window_spent(&policy) == 40, 100);
            assert!(spending_policy::total_spent(&policy) == 40, 101);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// A non-agent cannot spend under the policy.
    #[test]
    #[expected_failure(abort_code = 1, location = agent_firewall::spending_policy)]
    fun only_agent_can_spend() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        scenario.next_tx(OTHER);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 10, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::spending_policy)]
    fun per_tx_limit_enforced() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 150, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 3, location = agent_firewall::spending_policy)]
    fun daily_limit_enforced() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 120, false);
        {
            let mut clock = clock::create_for_testing(scenario.ctx());
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 80, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                // 80 + 50 > 120 => abort.
                spending_policy::check_and_update(
                    &mut policy, 50, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            clock::destroy_for_testing(clock);
        };
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 7, location = agent_firewall::spending_policy)]
    fun zero_amount_aborts() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 0, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    // ===== Allowlist =====

    #[test]
    #[expected_failure(abort_code = 4, location = agent_firewall::spending_policy)]
    fun whitelist_enforced() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, true);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 10, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// A required allowlist that is empty denies everyone: default is deny.
    #[test]
    #[expected_failure(abort_code = 4, location = agent_firewall::spending_policy)]
    fun empty_allowlist_denies_every_recipient() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, true);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 10, FOREIGN, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// Admin whitelists a recipient and the spend then passes; duplicates are
    /// ignored rather than appended.
    #[test]
    fun whitelist_allows_after_add_and_dedups() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, true);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::add_recipient<SUI>(&admin, &mut policy, RECIPIENT);
            spending_policy::add_recipient<SUI>(&admin, &mut policy, RECIPIENT);
            assert!(spending_policy::whitelist(&policy).length() == 1, 200);
            assert!(spending_policy::whitelist_contains(&policy, &RECIPIENT), 201);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 25, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            assert!(spending_policy::window_spent(&policy) == 25, 202);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    // ===== Daily window =====

    /// The window does not reset one millisecond before 24h.
    #[test]
    #[expected_failure(abort_code = 3, location = agent_firewall::spending_policy)]
    fun window_does_not_reset_one_ms_before_day() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 1000, 1000, false);
        {
            let mut clock = clock::create_for_testing(scenario.ctx());
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 1000, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            clock::set_for_testing(&mut clock, MS_PER_DAY - 1);
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                // One unit over budget while the window is still the old one.
                spending_policy::check_and_update(
                    &mut policy, 1, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            clock::destroy_for_testing(clock);
        };
        scenario.end();
    }

    // ===== Kill switch: revoke =====

    #[test]
    fun revoke_blocks_everything() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::revoke<SUI>(&admin, &mut policy);
            assert!(spending_policy::max_per_tx(&policy) == 0, 300);
            assert!(spending_policy::max_daily(&policy) == 0, 301);
            assert!(spending_policy::is_revoked(&policy), 302);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    /// PATCHED: revoke used to only zero the limits, so a later `set_limits`
    /// could resurrect a "killed" policy. The latch makes it terminal.
    #[test]
    #[expected_failure(abort_code = 6, location = agent_firewall::spending_policy)]
    fun revoke_is_irreversible() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::revoke<SUI>(&admin, &mut policy);
            spending_policy::set_limits<SUI>(&admin, &mut policy, 500, 5000);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    // ===== Pause =====

    #[test]
    #[expected_failure(abort_code = 5, location = agent_firewall::spending_policy)]
    fun pause_blocks_spending() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::pause_policy<SUI>(&admin, &mut policy);
            assert!(spending_policy::is_paused(&policy), 400);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 10, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// Pause -> unpause restores spending without touching the limits.
    #[test]
    fun pause_unpause_roundtrip() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::pause_policy<SUI>(&admin, &mut policy);
            spending_policy::unpause_policy<SUI>(&admin, &mut policy);
            assert!(!spending_policy::is_paused(&policy), 401);
            assert!(spending_policy::max_per_tx(&policy) == 100, 402);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 40, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            assert!(spending_policy::window_spent(&policy) == 40, 403);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// The owner path is authenticated against `policy.owner`, not the cap.
    #[test]
    fun owner_can_pause_and_unpause() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let mut policy = take_policy(&scenario);
            // ADMIN called create_policy, so ADMIN is the recorded owner.
            spending_policy::pause_policy_as_owner<SUI>(&mut policy, scenario.ctx());
            assert!(spending_policy::is_paused(&policy), 410);
            spending_policy::unpause_policy_as_owner<SUI>(&mut policy, scenario.ctx());
            assert!(!spending_policy::is_paused(&policy), 411);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 9, location = agent_firewall::spending_policy)]
    fun stranger_cannot_pause_as_owner() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        scenario.next_tx(OTHER);
        {
            let mut policy = take_policy(&scenario);
            spending_policy::pause_policy_as_owner<SUI>(&mut policy, scenario.ctx());
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    #[test]
    #[expected_failure(abort_code = 3, location = agent_firewall::spending_policy)]
    fun set_limits_rejects_invalid() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::set_limits<SUI>(&admin, &mut policy, 500, 100);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    // ===== Settlement path 2: approval proofs =====

    /// A bound, active policy issues a proof that records the authorized amount.
    #[test]
    fun generate_proof_happy_path() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 40, RECIPIENT, 60_000, &clock, scenario.ctx(),
            );
            assert!(spending_policy::proof_amount(&proof) == 40, 500);
            assert!(spending_policy::proof_recipient(&proof) == RECIPIENT, 501);
            assert!(
                spending_policy::proof_is_valid(&policy, &identity, &proof, &clock),
                502,
            );
            // The budget is debited at issuance, so an unused proof cannot double-spend.
            assert!(spending_policy::window_spent(&policy) == 40, 503);
            assert!(spending_policy::nonce(&policy) == 1, 504);
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// Unbound policy: fail closed, no proof.
    #[test]
    #[expected_failure(abort_code = 13, location = agent_firewall::spending_policy)]
    fun proof_requires_bound_identity() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        agent_identity::share_registry_for_testing(scenario.ctx());
        // A shared object is reachable only from the next transaction.
        scenario.next_tx(ADMIN);
        let mut registry: AgentRegistry = scenario.take_shared();
        let clock = clock::create_for_testing(scenario.ctx());
        let _id = agent_identity::register_agent(
            &mut registry, AGENT, string::utf8(b"ipfs://m"), &clock, scenario.ctx(),
        );
        test_scenario::return_shared(registry);
        clock::destroy_for_testing(clock);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 10, RECIPIENT, 1_000, &clock, scenario.ctx(),
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// THE KILL SWITCH: revoking the identity stops proof generation on-chain,
    /// even though the policy itself was never paused or revoked.
    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun proof_blocked_after_identity_revoke() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        {
            let admin = take_identity_admin(&mut scenario);
            let mut identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            // Minted, never taken from the sender: transfer it back directly.
            sui::transfer::public_transfer(admin, ADMIN);
        };
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 10, RECIPIENT, 1_000, &clock, scenario.ctx(),
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// An expired proof cannot be settled.
    #[test]
    #[expected_failure(abort_code = 10, location = agent_firewall::spending_policy)]
    fun expired_proof_cannot_be_consumed() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let mut clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 10, RECIPIENT, 1_000, &clock, scenario.ctx(),
            );
            clock::set_for_testing(&mut clock, 2_000);
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// A paused policy issues no proof.
    #[test]
    #[expected_failure(abort_code = 5, location = agent_firewall::spending_policy)]
    fun paused_policy_issues_no_proof() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::pause_policy<SUI>(&admin, &mut policy);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 10, RECIPIENT, 1_000, &clock, scenario.ctx(),
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// The identity-aware atomic gate enforces the kill switch too.
    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun check_with_identity_blocked_after_revoke() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        {
            let admin = take_identity_admin(&mut scenario);
            let mut identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            // Minted, never taken from the sender: transfer it back directly.
            sui::transfer::public_transfer(admin, ADMIN);
        };
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update_with_identity<SUI>(
                &mut policy, &identity, 10, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-3 admin pause =====

    /// REGRESSION TRSLSCA-3: after an admin pause the owner cannot re-pause to
    /// overwrite `paused_by_admin` with false, so the admin pause stays latched.
    #[test]
    #[expected_failure(abort_code = 19, location = agent_firewall::spending_policy)]
    fun owner_cannot_overwrite_admin_pause() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::pause_policy<SUI>(&admin, &mut policy);
            assert!(spending_policy::is_paused(&policy), 600);
            // ADMIN is also the recorded policy owner. This used to clear the flag.
            spending_policy::pause_policy_as_owner<SUI>(&mut policy, scenario.ctx());
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-3: the owner cannot lift an admin pause either.
    #[test]
    #[expected_failure(abort_code = 19, location = agent_firewall::spending_policy)]
    fun owner_cannot_lift_admin_pause() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            spending_policy::pause_policy<SUI>(&admin, &mut policy);
            spending_policy::unpause_policy_as_owner<SUI>(&mut policy, scenario.ctx());
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-1 validity cap =====

    /// REGRESSION TRSLSCA-1: the agent cannot ask for a lifetime above 5 minutes.
    #[test]
    #[expected_failure(abort_code = 14, location = agent_firewall::spending_policy)]
    fun proof_validity_above_cap_aborts() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            // One millisecond over the 300,000 ms cap.
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 10, RECIPIENT, 300_001, &clock, scenario.ctx(),
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-1: a zero lifetime is refused as well.
    #[test]
    #[expected_failure(abort_code = 14, location = agent_firewall::spending_policy)]
    fun proof_validity_zero_aborts() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 10, RECIPIENT, 0, &clock, scenario.ctx(),
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-1 PoC: an agent that asks for
    /// `validity_ms = u64::MAX - now` (a never-expiring proof) is refused at
    /// minting. This is the exact input from the HackenProof PoC.
    #[test]
    #[expected_failure(abort_code = 14, location = agent_firewall::spending_policy)]
    fun poc_uncapped_validity_aborts() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let mut clock = clock::create_for_testing(scenario.ctx());
            clock::set_for_testing(&mut clock, 1_000_000);
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy,
                &identity,
                100,
                RECIPIENT,
                0xFFFF_FFFF_FFFF_FFFF - 1_000_000,
                &clock,
                scenario.ctx(),
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-1 PoC: the identity kill switch trips in the same PTB,
    /// after the proof is minted. The proof is not valid and cannot be consumed.
    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun poc_proof_invalid_after_identity_revoke() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let mut identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 100, RECIPIENT, 300_000, &clock, scenario.ctx(),
            );
            // The kill switch trips after issuance, inside the same PTB.
            let admin = agent_identity::mint_admin_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            // Still inside the 300,000 ms window: expiry is not the reason.
            assert!(
                !spending_policy::proof_is_valid(&policy, &identity, &proof, &clock),
                700,
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
            sui::transfer::public_transfer(admin, ADMIN);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-4 bound policy on the plain gate =====

    /// REGRESSION TRSLSCA-4: the plain gate fails closed once the policy is bound
    /// to an identity, so the identity kill switch cannot be skipped.
    #[test]
    #[expected_failure(abort_code = 15, location = agent_firewall::spending_policy)]
    fun check_and_update_rejects_bound_policy() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 10, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-4: the PDF validation steps — bind an identity, revoke
    /// it, then call the plain gate. The gate aborts before any debit is taken.
    #[test]
    #[expected_failure(abort_code = 15, location = agent_firewall::spending_policy)]
    fun check_and_update_rejects_bound_revoked_policy() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        {
            let mut identity: AgentIdentity = scenario.take_shared();
            let admin = agent_identity::mint_admin_for_testing(scenario.ctx());
            let clock = clock::create_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            test_scenario::return_shared(identity);
            sui::transfer::public_transfer(admin, ADMIN);
            clock::destroy_for_testing(clock);
        };
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 10, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-7 u128 lifetime total =====

    /// REGRESSION TRSLSCA-7: a lifetime total above `u64::MAX` still accepts a
    /// spend. Before the widening this aborted with `ESpendOverflow`.
    #[test]
    fun total_spent_widens_past_u64_max() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            spending_policy::set_totals_for_testing<SUI>(
                &mut policy, 0xFFFF_FFFF_FFFF_FFFF, 0,
            );
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::check_and_update(
                &mut policy, 100, RECIPIENT, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            assert!(
                spending_policy::total_spent(&policy) == 0x1_0000_0000_0000_0063u128,
                620,
            );
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-7, reported vector: with both limits at 2^63 the agent
    /// pushes `total_spent` past `u64::MAX` inside two windows. The third spend
    /// must still succeed, and the sum must stay exact.
    #[test]
    fun total_spent_accumulates_across_windows() {
        let max = 1u64 << 63;
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, max, max, false);
        let mut clock = clock::create_for_testing(scenario.ctx());
        // Window 1 at t = 0.
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            spending_policy::check_and_update(
                &mut policy, max, RECIPIENT, &clock, scenario.ctx(),
            );
            test_scenario::return_shared(policy);
        };
        // One day and one bucket later: the first spend is outside the window.
        // The bucket is stamped with its end, so it can count up to `BUCKET_MS` longer.
        clock::set_for_testing(&mut clock, MS_PER_DAY + 1_350_000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            spending_policy::check_and_update(
                &mut policy, max, RECIPIENT, &clock, scenario.ctx(),
            );
            test_scenario::return_shared(policy);
        };
        // Total is now 2^64. Before the widening, this third spend aborted.
        let third = 3 * MS_PER_DAY;
        clock::set_for_testing(&mut clock, third);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            spending_policy::check_and_update(
                &mut policy, max, RECIPIENT, &clock, scenario.ctx(),
            );
            assert!(
                spending_policy::total_spent(&policy) == 0x1_8000_0000_0000_0000u128,
                621,
            );
            test_scenario::return_shared(policy);
        };
        clock::destroy_for_testing(clock);
        scenario.end();
    }

    // ===== Regression: TRSLSCA-8 window boundary =====

    /// REGRESSION TRSLSCA-8: at the exact 24h boundary the previous spend still
    /// counts, so the agent cannot spend `max_daily` again (the old 2x boundary).
    #[test]
    #[expected_failure(abort_code = 3, location = agent_firewall::spending_policy)]
    fun window_boundary_does_not_double_budget() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 1000, 1000, false);
        {
            let mut clock = clock::create_for_testing(scenario.ctx());
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 1000, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            // Exactly one day later: the old window is over, but its spend is still
            // inside the last 24h, so the carry must keep the budget closed.
            clock::set_for_testing(&mut clock, MS_PER_DAY);
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 1, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            clock::destroy_for_testing(clock);
        };
        scenario.end();
    }

    /// The carry is not permanent: two days later the budget is usable again.
    #[test]
    fun window_reopens_after_two_days() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 1000, 1000, false);
        {
            let mut clock = clock::create_for_testing(scenario.ctx());
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 1000, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            clock::set_for_testing(&mut clock, 2 * MS_PER_DAY);
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 400, RECIPIENT, &clock, scenario.ctx(),
                );
                assert!(spending_policy::window_spent(&policy) == 400, 620);
                assert!(spending_policy::total_spent(&policy) == 1400, 621);
                test_scenario::return_shared(policy);
            };
            clock::destroy_for_testing(clock);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-8 prorated-carry bypass =====

    /// REGRESSION TRSLSCA-8: the prorated-carry bypass. Spend the full daily cap
    /// at `t = DAY - 1 ms`, then try the full cap again at `t = 2 * DAY - 2 s`.
    /// The old carry rounded down to 0 there, so it allowed 2x `max_daily` inside
    /// one rolling 24h. The first spend is still inside `(now - 24h, now]`, so the
    /// rolling ledger must abort the second spend.
    #[test]
    #[expected_failure(abort_code = 3, location = agent_firewall::spending_policy)]
    fun window_prorated_carry_bypass_aborts() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 1000, 1000, false);
        {
            let mut clock = clock::create_for_testing(scenario.ctx());
            clock::set_for_testing(&mut clock, MS_PER_DAY - 1);
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 1000, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            // 2 s before the second day: 1999 ms after the first spend, well
            // inside 24h. The old prorated carry was 0 at this instant.
            clock::set_for_testing(&mut clock, 2 * MS_PER_DAY - 2_000);
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                spending_policy::check_and_update(
                    &mut policy, 1000, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            clock::destroy_for_testing(clock);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-1 in-PTB settlement checks =====

    /// REGRESSION TRSLSCA-1: the identity kill switch trips after issuance, in
    /// the same PTB. The proof cannot be consumed.
    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun checked_consume_blocked_after_identity_revoke() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let mut identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 40, RECIPIENT, 60_000, &clock, scenario.ctx(),
            );
            let admin = agent_identity::mint_admin_for_testing(scenario.ctx());
            agent_identity::revoke_agent(&admin, &mut identity, &clock);
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            // Unreachable: the call above aborts. Kept so the values are consumed.
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
            sui::transfer::public_transfer(admin, ADMIN);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-1: a proof is minted and consumed inside one PTB while
    /// the policy is live and the bound identity is active.
    #[test]
    fun checked_consume_happy_path() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 40, RECIPIENT, 60_000, &clock, scenario.ctx(),
            );
            assert!(
                spending_policy::proof_is_valid(&policy, &identity, &proof, &clock),
                620,
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            assert!(spending_policy::window_spent(&policy) == 40, 621);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-1: the owner pauses the policy after issuance, in the
    /// same PTB. The proof cannot be consumed.
    #[test]
    #[expected_failure(abort_code = 5, location = agent_firewall::spending_policy)]
    fun checked_consume_blocked_after_owner_pause() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 40, RECIPIENT, 60_000, &clock, scenario.ctx(),
            );
            let admin = spending_policy::mint_admin_for_testing(scenario.ctx());
            spending_policy::pause_policy<SUI>(&admin, &mut policy);
            spending_policy::consume_approval_proof<SUI>(
                &policy, &identity, proof, &clock,
            );
            // Unreachable: the call above aborts.
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
            sui::transfer::public_transfer(admin, ADMIN);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-1: a proof minted under policy A cannot be consumed
    /// against a different live policy B in the same PTB, even when both are
    /// bound to the same identity. Policy B is shared last, so it is taken first.
    #[test]
    #[expected_failure(abort_code = 11, location = agent_firewall::spending_policy)]
    fun checked_consume_rejects_proof_from_other_policy() {
        let mut scenario = test_scenario::begin(ADMIN);
        let _agent_id = setup_bound(&mut scenario, 100, 1000);
        // Policy B, bound to the same identity, created before the mint.
        {
            let admin: AdminCap = scenario.take_from_sender();
            let clock = clock::create_for_testing(scenario.ctx());
            spending_policy::share_policy_for_testing<SUI>(
                &admin, AGENT, 100, 1000, false, &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            scenario.return_to_sender(admin);
        };
        scenario.next_tx(ADMIN);
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut policy_b: SpendingPolicy<SUI> = scenario.take_shared();
            let identity: AgentIdentity = scenario.take_shared();
            spending_policy::bind_identity<SUI>(
                &admin, &mut policy_b, &identity, scenario.ctx(),
            );
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy_b);
            scenario.return_to_sender(admin);
        };
        scenario.next_tx(AGENT);
        {
            let policy_b: SpendingPolicy<SUI> = scenario.take_shared();
            let mut policy_a: SpendingPolicy<SUI> = scenario.take_shared();
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy_a, &identity, 40, RECIPIENT, 60_000, &clock, scenario.ctx(),
            );
            spending_policy::consume_approval_proof<SUI>(
                &policy_b, &identity, proof, &clock,
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy_a);
            test_scenario::return_shared(policy_b);
        };
        scenario.end();
    }

    // ===== Regression: HackenProof pre-mainnet note 1 =====

    /// NOTE 1: a high-frequency agent must not be starved by ledger merging.
    /// 100 spends of 10 in 100 minutes fill `max_daily` (1000). With the old
    /// merge, one aggregate entry kept the old amounts counted and blocked the
    /// agent for a full 24 h. With time buckets the amounts leave the window on
    /// schedule, so the agent can spend again.
    #[test]
    fun ledger_handles_more_than_64_spends_in_a_window() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 10, 1000, false);
        let mut clock = clock::create_for_testing(scenario.ctx());
        let mut i = 0;
        while (i < 100) {
            // One spend per minute; time only moves forward.
            clock::increment_for_testing(&mut clock, 60_000);
            scenario.next_tx(AGENT);
            {
                let mut policy = take_policy(&scenario);
                // Every spend must pass: 100 x 10 = 1000 = max_daily.
                spending_policy::check_and_update(
                    &mut policy, 10, RECIPIENT, &clock, scenario.ctx(),
                );
                test_scenario::return_shared(policy);
            };
            i = i + 1;
        };
        scenario.next_tx(AGENT);
        {
            let policy = take_policy(&scenario);
            assert!(spending_policy::window_spent(&policy) == 1000, 800);
            test_scenario::return_shared(policy);
        };
        // 24 h 30 min after the first spend: the oldest buckets left the window.
        clock::increment_for_testing(&mut clock, MS_PER_DAY + 30 * 60_000 - 100 * 60_000);
        scenario.next_tx(AGENT);
        {
            let mut policy = take_policy(&scenario);
            // The spend rolls the window first, then checks the budget. It must
            // succeed: only 780 of the 1000 is still inside the window.
            spending_policy::check_and_update(
                &mut policy, 10, RECIPIENT, &clock, scenario.ctx(),
            );
            assert!(spending_policy::window_spent(&policy) == 790, 801);
            test_scenario::return_shared(policy);
        };
        clock::destroy_for_testing(clock);
        scenario.end();
    }

    // ===== Regression: HackenProof pre-mainnet note 2 =====

    /// NOTE 2: a recipient removed after the proof is minted cannot settle.
    ///
    /// The proof has `key` without `store`, so it cannot leave the PTB that mints
    /// it (TRSLSCA-2). The mint and the consume must be in one transaction. The
    /// `AdminCap` is given to the agent so the same sender can mint, remove the
    /// recipient and then try to settle.
    #[test]
    #[expected_failure(abort_code = 4, location = agent_firewall::spending_policy)]
    fun consume_rejects_recipient_removed_after_issue() {
        let mut scenario = test_scenario::begin(ADMIN);
        // Whitelist policy, shared identity, binding and one allowed recipient.
        setup(&mut scenario, 100, 1000, true);
        agent_identity::share_registry_for_testing(scenario.ctx());
        scenario.next_tx(ADMIN);
        let mut registry: AgentRegistry = scenario.take_shared();
        {
            let clock = clock::create_for_testing(scenario.ctx());
            let _id = agent_identity::register_agent(
                &mut registry, AGENT, string::utf8(b"ipfs://m"), &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
        };
        test_scenario::return_shared(registry);
        scenario.next_tx(ADMIN);
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut policy: SpendingPolicy<SUI> = scenario.take_shared();
            spending_policy::add_recipient<SUI>(&admin, &mut policy, RECIPIENT);
            {
                let identity: AgentIdentity = scenario.take_shared();
                spending_policy::bind_identity<SUI>(&admin, &mut policy, &identity, scenario.ctx());
                test_scenario::return_shared(identity);
            };
            test_scenario::return_shared(policy);
            // Hand the capability to the agent for the next transaction.
            sui::transfer::public_transfer(admin, AGENT);
        };
        scenario.next_tx(AGENT);
        {
            let admin: AdminCap = scenario.take_from_sender();
            let mut policy: SpendingPolicy<SUI> = scenario.take_shared();
            let identity: AgentIdentity = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            // The proof is minted while the recipient is still allowed.
            let proof = spending_policy::generate_approval_proof<SUI>(
                &mut policy, &identity, 40, RECIPIENT, 60_000, &clock, scenario.ctx(),
            );
            // The recipient leaves the allowlist before settlement.
            spending_policy::remove_recipient<SUI>(&admin, &mut policy, RECIPIENT);
            // Settlement must abort with ERecipientNotAllowed (4).
            spending_policy::consume_approval_proof<SUI>(&policy, &identity, proof, &clock);
            // Unreachable: the consume above aborts. The cleanup keeps the
            // locals consumed so the test module compiles.
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    // ===== Regression: TRSLSCA-9 bind_identity =====

    /// REGRESSION TRSLSCA-9: a policy owner cannot bind an identity that another
    /// address owns.
    #[test]
    #[expected_failure(abort_code = 17, location = agent_firewall::spending_policy)]
    fun bind_identity_rejects_foreign_owner() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        agent_identity::share_registry_for_testing(scenario.ctx());
        // Register from OTHER, so the identity owner is not the policy owner.
        scenario.next_tx(OTHER);
        let mut registry: AgentRegistry = scenario.take_shared();
        let clock = clock::create_for_testing(scenario.ctx());
        let _id = agent_identity::register_agent(
            &mut registry, AGENT, string::utf8(b"ipfs://m"), &clock, scenario.ctx(),
        );
        clock::destroy_for_testing(clock);
        test_scenario::return_shared(registry);
        scenario.next_tx(ADMIN);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            let identity: AgentIdentity = scenario.take_shared();
            spending_policy::bind_identity<SUI>(
                &admin, &mut policy, &identity, scenario.ctx(),
            );
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-9: a bound policy refuses a second, different identity.
    #[test]
    #[expected_failure(abort_code = 18, location = agent_firewall::spending_policy)]
    fun bind_identity_rejects_second_identity() {
        let mut scenario = test_scenario::begin(ADMIN);
        let bound_id = setup_bound(&mut scenario, 100, 1000);
        // Second identity for the same agent, owned by the same policy owner.
        {
            let mut registry: AgentRegistry = scenario.take_shared();
            let clock = clock::create_for_testing(scenario.ctx());
            let _id = agent_identity::register_agent(
                &mut registry, AGENT, string::utf8(b"ipfs://m2"), &clock, scenario.ctx(),
            );
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(registry);
        };
        scenario.next_tx(ADMIN);
        {
            let admin = take_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            // Two identities are shared now; pick the one that is not bound.
            let first: AgentIdentity = scenario.take_shared();
            let second: AgentIdentity = scenario.take_shared();
            if (agent_identity::agent_id(&first) != bound_id) {
                spending_policy::bind_identity<SUI>(
                    &admin, &mut policy, &first, scenario.ctx(),
                );
            } else {
                spending_policy::bind_identity<SUI>(
                    &admin, &mut policy, &second, scenario.ctx(),
                );
            };
            test_scenario::return_shared(first);
            test_scenario::return_shared(second);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
        };
        scenario.end();
    }

    /// REGRESSION TRSLSCA-9 / gap G9: a revoked identity can never be bound,
    /// so the kill switch is enforced at binding time, not only at proof time.
    #[test]
    #[expected_failure(abort_code = 2, location = agent_firewall::agent_identity)]
    fun bind_identity_rejects_revoked_identity() {
        let mut scenario = test_scenario::begin(ADMIN);
        setup(&mut scenario, 100, 1000, false);
        agent_identity::share_registry_for_testing(scenario.ctx());
        scenario.next_tx(ADMIN);
        let mut registry: AgentRegistry = scenario.take_shared();
        let clock = clock::create_for_testing(scenario.ctx());
        let _id = agent_identity::register_agent(
            &mut registry, AGENT, string::utf8(b"ipfs://m"), &clock, scenario.ctx(),
        );
        test_scenario::return_shared(registry);
        scenario.next_tx(ADMIN);
        {
            let admin = take_admin(&mut scenario);
            let identity_admin = take_identity_admin(&mut scenario);
            let mut policy = take_policy(&scenario);
            let mut identity: AgentIdentity = scenario.take_shared();
            agent_identity::revoke_agent(&identity_admin, &mut identity, &clock);
            spending_policy::bind_identity<SUI>(
                &admin, &mut policy, &identity, scenario.ctx(),
            );
            // Unreachable: bind_identity aborts above. Kept so that every value
            // is consumed on all paths.
            test_scenario::return_shared(identity);
            test_scenario::return_shared(policy);
            scenario.return_to_sender(admin);
            sui::transfer::public_transfer(identity_admin, ADMIN);
            clock::destroy_for_testing(clock);
        };
        scenario.end();
    }
}
