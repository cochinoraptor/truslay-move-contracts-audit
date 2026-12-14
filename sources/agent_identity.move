/// agent_identity.move — On-chain identity for AI agents (ERC-8004 analogue).
///
/// Design (DECISIONS.md D7), frozen for the Q1 2027 firewall integration:
/// * `AgentRegistry` is shared and created in `init`; it is the global id counter
///   and holds the governor address.
/// * `AdminCap` is minted to the publisher in `init`. Every privileged mutation
///   takes `&AdminCap`: the capability IS the authorization, never a
///   caller-supplied address.
/// * `AgentIdentity` is SHARED, not owned. Sui only accepts objects as
///   transaction inputs when the sender owns them, so an admin-held identity
///   could never be revoked by the governor while the agent holds it. Sharing it
///   lets the governor revoke and the agent record actions in their own
///   transactions. Authorization therefore lives in the `owner` / `agent` fields
///   and is checked against `ctx.sender()`, never against object ownership.
/// * `revoked` is a one-way latch: there is no `unrevoke`, so a revocation can
///   never be undone by a later transaction.
module agent_firewall::agent_identity {
    use std::string::{Self, String};
    use sui::clock::{Self, Clock};
    use sui::event;
    use sui::object::{Self, UID};
    use sui::transfer;
    use sui::tx_context::{Self, TxContext};

    // ---------- Limits ----------
    /// Upper bound on metadata URIs so registration gas cannot be griefed.
    const MAX_METADATA_LEN: u64 = 512;

    // ---------- Errors ----------
    /// Caller does not hold the AdminCap required by this path.
    const ENotAdmin: u64 = 1;
    /// The agent identity has been revoked (kill switch tripped).
    const EAgentRevoked: u64 = 2;
    /// Metadata URI is empty or longer than `MAX_METADATA_LEN`.
    const EMetadataTooLong: u64 = 3;
    /// Agent operational address is the zero address.
    const EInvalidAgent: u64 = 4;
    /// Caller is not the identity owner.
    const ENotOwner: u64 = 5;
    /// Registry counter would overflow (unreachable in practice, explicit guard).
    const ERegistryOverflow: u64 = 6;
    /// Caller is neither the identity owner nor its operational agent.
    const ENotAuthorized: u64 = 7;

    /// Governance capability: minted once, in `init`, to the publisher.
    ///
    /// TRSLSCA-6: `store` is NOT needed to hand the cap out of `init`.
    /// `transfer::transfer` accepts a `key`-only object; only `public_transfer`
    /// (generic code, the test harness, custody tooling) needs `key + store`.
    /// `store` is kept for that composition, and it grants no authority:
    /// authority is possession of this object. Every privileged path takes
    /// `&AdminCap`, never a caller-supplied address. Keep the cap on a multi-sig
    /// or custody address in production.
    public struct AdminCap has key, store {
        id: UID,
    }

    /// Global agent registry. Shared, readable by anyone, mutated through this module.
    public struct AgentRegistry has key {
        id: UID,
        /// Monotonic counter; the id of an agent is its predecessor + 1.
        total_agents: u64,
        /// Address recorded as the deploy-time governor (publisher in `init`).
        /// Exposed by `governor()` for off-chain monitors. It is NOT an
        /// authorization source: authority is the `AdminCap`, so a stale or
        /// unused governor address cannot grant rights (TRSLSCA-6).
        governor: address,
    }

    /// Identity of one agent. Shared object, so both governor and agent can reach it.
    public struct AgentIdentity has key {
        id: UID,
        /// Sequential registry id (1, 2, 3, ...). Stable across the object's life.
        agent_id: u64,
        /// Human owner that registered the agent (governance address).
        owner: address,
        /// Operational address allowed to spend under a spending policy.
        /// Set once at registration and never mutable: this is what binds a
        /// policy to an identity, so a rotated key needs a new identity on purpose.
        agent: address,
        /// Metadata URI (name, capabilities, public key location).
        metadata_uri: String,
        /// Reputation counter: +1 per recorded action, penalizable by the governor.
        reputation: u64,
        /// Registration time (ms since epoch).
        created_ms: u64,
        /// Last metadata update time (ms since epoch).
        updated_ms: u64,
        /// One-way kill switch. Once true, no approval can ever be issued for it.
        revoked: bool,
    }

    // ---------- Events ----------
    /// Emitted when a new agent identity is registered.
    public struct AgentRegistered has copy, drop {
        agent_id: u64,
        owner: address,
        agent: address,
        metadata_uri: String,
        at_ms: u64,
    }

    /// Emitted when the metadata URI changes.
    public struct AgentMetadataUpdated has copy, drop {
        agent_id: u64,
        metadata_uri: String,
        at_ms: u64,
    }

    /// Emitted when an identity is revoked (kill switch).
    public struct AgentRevoked has copy, drop {
        agent_id: u64,
        owner: address,
        agent: address,
        at_ms: u64,
    }

    /// Emitted per recorded action; lets any auditor rebuild history without permission.
    public struct AgentAction has copy, drop {
        agent_id: u64,
        kind: String,
        amount: u64,
        recipient: address,
        at_ms: u64,
    }

    /// Emitted when the governor penalizes an agent.
    public struct AgentPenalized has copy, drop {
        agent_id: u64,
        amount: u64,
        reputation_after: u64,
        at_ms: u64,
    }

    /// Creates the shared registry and hands the governance cap to the publisher.
    fun init(ctx: &mut TxContext) {
        let registry = AgentRegistry {
            id: object::new(ctx),
            total_agents: 0,
            governor: ctx.sender(),
        };
        transfer::share_object(registry);
        transfer::public_transfer(AdminCap { id: object::new(ctx) }, ctx.sender());
    }

    // ---------- Lifecycle ----------

    /// Registers a new agent identity and shares it. Permissionless by design:
    /// creating an identity grants no spending rights, because a spending policy
    /// must be explicitly bound to it by the admin (`spending_policy::bind_identity`).
    /// Returns the assigned `agent_id`.
    public fun register_agent(
        registry: &mut AgentRegistry,
        agent: address,
        metadata_uri: String,
        clock: &Clock,
        ctx: &mut TxContext,
    ): u64 {
        assert!(agent != @0x0, EInvalidAgent);
        assert!(is_valid_metadata(&metadata_uri), EMetadataTooLong);
        assert!(
            registry.total_agents < 0xFFFF_FFFF_FFFF_FFFF,
            ERegistryOverflow,
        );

        registry.total_agents = registry.total_agents + 1;
        let agent_id = registry.total_agents;
        let now = clock.timestamp_ms();

        let identity = AgentIdentity {
            id: object::new(ctx),
            agent_id,
            owner: ctx.sender(),
            agent,
            metadata_uri,
            reputation: 0,
            created_ms: now,
            updated_ms: now,
            revoked: false,
        };

        event::emit(AgentRegistered {
            agent_id,
            owner: identity.owner,
            agent,
            metadata_uri: identity.metadata_uri,
            at_ms: now,
        });

        // Shared, not transferred: the governor must be able to reach it.
        transfer::share_object(identity);
        agent_id
    }

    /// Updates the metadata URI. Admin only, and never on a revoked identity:
    /// revocation is terminal, so post-revocation edits would rewrite history.
    public fun update_metadata(
        _admin: &AdminCap,
        identity: &mut AgentIdentity,
        metadata_uri: String,
        clock: &Clock,
    ) {
        assert!(!identity.revoked, EAgentRevoked);
        assert!(is_valid_metadata(&metadata_uri), EMetadataTooLong);

        let now = clock.timestamp_ms();
        identity.metadata_uri = metadata_uri;
        identity.updated_ms = now;

        event::emit(AgentMetadataUpdated {
            agent_id: identity.agent_id,
            metadata_uri: identity.metadata_uri,
            at_ms: now,
        });
    }

    /// KILL SWITCH. Admin only. Idempotent: revoking twice is a no-op, so a
    /// retried incident-response transaction cannot fail. Irreversible by design.
    public fun revoke_agent(_admin: &AdminCap, identity: &mut AgentIdentity, clock: &Clock) {
        if (identity.revoked) return;
        identity.revoked = true;
        let now = clock.timestamp_ms();
        event::emit(AgentRevoked {
            agent_id: identity.agent_id,
            owner: identity.owner,
            agent: identity.agent,
            at_ms: now,
        });
    }

    /// Owner-initiated revocation, for when the owner is not the cap holder.
    /// The sender is authenticated by the runtime; the identity is shared, so
    /// the `owner` field is the only authority that can be trusted here.
    public fun revoke_agent_as_owner(
        identity: &mut AgentIdentity,
        clock: &Clock,
        ctx: &TxContext,
    ) {
        assert!(ctx.sender() == identity.owner, ENotOwner);
        if (identity.revoked) return;
        identity.revoked = true;
        let now = clock.timestamp_ms();
        event::emit(AgentRevoked {
            agent_id: identity.agent_id,
            owner: identity.owner,
            agent: identity.agent,
            at_ms: now,
        });
    }

    /// Records an on-chain action (a payment, an approval, ...).
    /// Deliberately does NOT take `&AdminCap`: the firewall records the agent's
    /// own actions, and the call is legitimate only while the agent is active.
    ///
    /// TRSLSCA-5: the sender must be the identity owner or its operational
    /// agent. Before this check any address could inflate reputation, emit a
    /// forged `AgentAction` and undo `penalize`. Reputation is still
    /// self-reported, so treat it as a hint, never as a verified score.
    public fun record_action(
        identity: &mut AgentIdentity,
        kind: String,
        amount: u64,
        recipient: address,
        clock: &Clock,
        ctx: &TxContext,
    ) {
        assert!(
            ctx.sender() == identity.owner || ctx.sender() == identity.agent,
            ENotAuthorized,
        );
        assert_active(identity);
        identity.reputation = identity.reputation + 1;
        event::emit(AgentAction {
            agent_id: identity.agent_id,
            kind,
            amount,
            recipient,
            at_ms: clock.timestamp_ms(),
        });
    }

    /// Deducts reputation. Admin only.
    ///
    /// PATCHED: the previous version took `by: address` and checked
    /// `by == registry.governor`. That argument was attacker-controlled, so any
    /// caller could pass the governor's address and penalize any agent. The
    /// capability replaces the spoofable address.
    public fun penalize(
        _admin: &AdminCap,
        identity: &mut AgentIdentity,
        amount: u64,
        clock: &Clock,
    ) {
        identity.reputation = if (identity.reputation >= amount) {
            identity.reputation - amount
        } else {
            0
        };
        event::emit(AgentPenalized {
            agent_id: identity.agent_id,
            amount,
            reputation_after: identity.reputation,
            at_ms: clock.timestamp_ms(),
        });
    }

    // ---------- Guards / views ----------

    /// Aborts with EAgentRevoked if the identity is revoked. The kill switch that
    /// `spending_policy` calls before issuing any approval proof.
    public fun assert_active(identity: &AgentIdentity) {
        assert!(!identity.revoked, EAgentRevoked);
    }

    /// True while the identity may spend. Use `assert_active` on state-changing paths.
    public fun verify_agent(identity: &AgentIdentity): bool {
        !identity.revoked
    }

    /// Alias kept for the firewall's kill-switch call sites (`is_agent_active`).
    public fun is_agent_active(identity: &AgentIdentity): bool {
        !identity.revoked
    }

    public fun agent_id(identity: &AgentIdentity): u64 { identity.agent_id }
    public fun owner_of(identity: &AgentIdentity): address { identity.owner }
    /// Operational address that spending policies must be bound to.
    public fun agent_of(identity: &AgentIdentity): address { identity.agent }
    public fun reputation(identity: &AgentIdentity): u64 { identity.reputation }
    public fun metadata_uri(identity: &AgentIdentity): String { identity.metadata_uri }
    public fun is_revoked(identity: &AgentIdentity): bool { identity.revoked }
    public fun created_ms(identity: &AgentIdentity): u64 { identity.created_ms }
    public fun updated_ms(identity: &AgentIdentity): u64 { identity.updated_ms }

    public fun total_agents(registry: &AgentRegistry): u64 { registry.total_agents }
    public fun governor(registry: &AgentRegistry): address { registry.governor }

    /// Empty URIs and oversized URIs are both rejected; a blank URI would make
    /// the identity unidentifiable off-chain.
    fun is_valid_metadata(metadata_uri: &String): bool {
        let len = string::length(metadata_uri);
        len > 0 && len <= MAX_METADATA_LEN
    }

    // ---------- Test support ----------
    // The test runner does not execute `init` (DECISIONS.md D9), so tests build
    // the registry and the cap explicitly.
    #[test_only]
    public fun share_registry_for_testing(ctx: &mut TxContext) {
        transfer::share_object(AgentRegistry {
            id: object::new(ctx),
            total_agents: 0,
            governor: ctx.sender(),
        })
    }

    #[test_only]
    public fun mint_admin_for_testing(ctx: &mut TxContext): AdminCap {
        AdminCap { id: object::new(ctx) }
    }

    // ----------
    // Tests: contracts/agent_firewall/tests/agent_identity_tests.move
    // ----------
}
