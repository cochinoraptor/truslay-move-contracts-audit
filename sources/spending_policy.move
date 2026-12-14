/// spending_policy.move — On-chain spending control for a governed AI agent.
///
/// ARCHITECTURE (read this before reviewing the code):
///
/// This module NEVER moves funds. It moves AUTHORIZATION. Two settlement paths
/// are supported, and both are enforced on-chain:
///
/// 1. `check_and_update` — the atomic gate used by the current firewall. It is
///    called in the SAME PTB as the `Coin<USDC>` split and transfer, so an abort
///    here reverts the payment too. The transaction digest is the proof.
/// 2. `generate_approval_proof` — mints an `ApprovalProof` capability object that
///    is only produced after every control passes. It is the artifact an
///    off-chain settlement service (Circle, a treasury signer, a PSP) can require
///    before it releases funds, and `consume_approval_proof` burns it for
///    single use.
///
/// IMPORTANT, for auditors and integrators: Sui has no ERC-20 style allowance
/// and Circle's `usdc::USDC` on Sui exposes no "approve" entry point. An
/// `ApprovalProof` is therefore an on-chain attestation that a settlement
/// service chooses to honor — it is NOT a signature Circle verifies, and it is
/// not by itself a transfer restriction. The only on-chain guarantee that a
/// payment cannot happen without authorization is path 1 (same-PTB abort).
/// Never let a new integration treat a proof as authorization to skip the
/// atomic gate.
///
/// Invariants:
/// * All amounts are in micro-units (USDC has 6 decimals on Sui), type `u64`.
/// * `max_per_tx <= max_daily` always holds; `set_limits` re-validates it.
/// * `revoked` is a one-way latch. It is never cleared, and `set_limits` /
///   `unpause_policy` refuse to run on a revoked policy, so a kill switch cannot
///   be undone by reconfiguring limits.
/// * `window_spent` is the sum of every spend still inside the trailing 24h
///   window and never exceeds `max_daily`, so all budget math is
///   subtraction-based and cannot overflow.
/// * `clock` is the native Sui Clock, so the daily window cannot be manipulated
///   by the transaction.
module agent_firewall::spending_policy {
    use sui::clock::{Self, Clock};
    use sui::event;
    use sui::object::{Self, ID, UID};
    use sui::transfer;
    use sui::tx_context::{Self, TxContext};
    use agent_firewall::agent_identity::{Self, AgentIdentity};

    /// Window length in ms (86_400_000) for the daily limit.
    const DAY_MS: u64 = 86_400_000;
    /// Hard cap on allowlist size, to bound the gas of every policy check.
    const MAX_RECIPIENTS: u64 = 128;
    /// TRSLSCA-1: longest proof lifetime the caller may request (5 minutes).
    /// The agent used to pick any `validity_ms`, so a proof could outlive the
    /// policy's kill switch. A short TTL bounds that exposure.
    const MAX_PROOF_VALIDITY_MS: u64 = 300_000;
    /// TRSLSCA-8: hard cap on the rolling-window ledger. When the cap is hit,
    /// `record_spend` merges the two front entries, so the ledger stays bounded
    /// and the merge is conservative: a spend can expire later, never earlier.
    const MAX_SPEND_ENTRIES: u64 = 64;

    // ---------- Errors ----------
    /// Caller is not the policy's agent.
    const ENotAgent: u64 = 1;
    /// Amount exceeds `max_per_tx`, or limits are invalid.
    const EExceedsPerTx: u64 = 2;
    /// Amount would exceed the remaining daily budget, or limits are invalid.
    const EExceedsDaily: u64 = 3;
    /// Recipient is not on the allowlist while `whitelist_required` is set.
    const ERecipientNotAllowed: u64 = 4;
    /// Policy is paused (reversible).
    const EPolicyPaused: u64 = 5;
    /// Policy is revoked (irreversible).
    const EPolicyRevoked: u64 = 6;
    /// Zero amount requested.
    const EInvalidAmount: u64 = 7;
    /// Zero address supplied where a real address is required.
    const EZeroAddress: u64 = 8;
    /// Caller is not the policy owner.
    const ENotOwner: u64 = 9;
    /// Proof validity window has elapsed.
    const EProofExpired: u64 = 10;
    /// Policy is not bound to the supplied identity, or bound to a different one.
    const EIdentityMismatch: u64 = 11;
    /// Allowlist is at `MAX_RECIPIENTS`.
    const ETooManyRecipients: u64 = 12;
    /// Policy has no bound identity, so no proof may be issued.
    const EIdentityNotBound: u64 = 13;
    /// `validity_ms` is zero or above `MAX_PROOF_VALIDITY_MS`.
    const EValidityTooLong: u64 = 14;
    /// Policy is bound to an identity, so the identity-aware gate is required.
    const EIdentityRequired: u64 = 15;
    /// `total_spent` would overflow u64.
    const ESpendOverflow: u64 = 16;
    /// Identity owner differs from the policy owner.
    const EIdentityOwnerMismatch: u64 = 17;
    /// Policy is already bound to a different identity.
    const EAlreadyBound: u64 = 18;
    /// The pause was set by the admin, so only the admin may lift it.
    const EPausedByAdmin: u64 = 19;

    /// Governance capability: minted in `init` to the publisher.
    /// TRSLSCA-6: `store` only lets generic code move the cap (`public_transfer`).
    /// Authority is possession of this object, not `store`. Keep it on a
    /// multi-sig or custody address in production.
    public struct AdminCap has key, store {
        id: UID,
    }

    /// One accepted spend inside the rolling 24h window (TRSLSCA-8).
    public struct SpendEntry has store, drop {
        at_ms: u64,
        amount: u64,
    }

    /// Spending policy of one agent. Shared and auditable by anyone; mutable only
    /// through this module's functions.
    public struct SpendingPolicy<phantom T> has key {
        id: UID,
        /// Governance address recorded at creation (the `create_policy` caller).
        owner: address,
        /// Sui address authorized to spend under this policy.
        agent: address,
        /// Identity bound to this policy by the admin, 0 until `bind_identity`.
        agent_identity_id: u64,
        /// True once `bind_identity` has run. Proofs require it (fail closed).
        identity_bound: bool,
        /// Maximum amount per transaction (micro-units of T).
        max_per_tx: u64,
        /// Maximum amount per 24h window (micro-units of T).
        max_daily: u64,
        /// Lifetime spend.
        total_spent: u64,
        /// Start of the trailing 24h window at the last evaluation (ms since
        /// epoch; 0 while the clock is younger than one day).
        window_start_ms: u64,
        /// Cached sum of every spend inside `(now - 24h, now]`. Kept equal to the
        /// sum of `recent_spends`, so views and events keep their meaning.
        window_spent: u64,
        /// Timestamp and amount of every spend inside the rolling window.
        /// TRSLSCA-8: the budget is this exact sum, not a counter that resets.
        recent_spends: vector<SpendEntry>,
        /// On-chain allowlist.
        allowed_recipients: vector<address>,
        /// When true, a recipient outside the allowlist aborts.
        whitelist_required: bool,
        /// REVERSIBLE freeze (D14): while paused, no approval is issued.
        paused: bool,
        /// True when the pause came from the admin cap, so the owner path cannot
        /// lift it (TRSLSCA-3).
        paused_by_admin: bool,
        /// IRREVERSIBLE kill switch.
        revoked: bool,
        /// Monotonic counter; makes every issued proof unique.
        nonce: u64,
    }

    /// Capability minted only after every policy control passes.
    /// `key` without `drop`: it cannot be discarded silently, it must be consumed
    /// or transferred, which keeps settlement auditable.
    ///
    /// TRSLSCA-2: `store` lets the proof leave the minting PTB, so the documented
    /// hand-off to a settlement service works. Use `transfer_approval_proof`.
    public struct ApprovalProof has key, store {
        id: UID,
        /// Policy object id this proof was issued under.
        policy_id: ID,
        /// Value of the policy's nonce when issued (uniqueness).
        policy_nonce: u64,
        /// Bound identity id.
        agent_id: u64,
        /// Agent that requested the proof.
        agent: address,
        /// Authorized amount (micro-units).
        amount: u64,
        /// Authorized recipient.
        recipient: address,
        /// Issue and expiry timestamps (ms since epoch).
        issued_at_ms: u64,
        expires_at_ms: u64,
    }

    // ---------- Events ----------
    public struct PolicyCreated has copy, drop {
        policy_id: ID,
        owner: address,
        agent: address,
        max_per_tx: u64,
        max_daily: u64,
        whitelist_required: bool,
    }

    public struct RecipientAdded has copy, drop {
        policy_id: ID,
        recipient: address,
        allowlist_size: u64,
    }

    public struct RecipientRemoved has copy, drop {
        policy_id: ID,
        recipient: address,
        allowlist_size: u64,
    }

    public struct LimitsUpdated has copy, drop {
        policy_id: ID,
        max_per_tx: u64,
        max_daily: u64,
    }

    public struct PolicyRevoked has copy, drop {
        policy_id: ID,
        agent: address,
    }

    public struct PolicyPaused has copy, drop {
        policy_id: ID,
    }

    public struct PolicyUnpaused has copy, drop {
        policy_id: ID,
    }

    public struct IdentityBound has copy, drop {
        policy_id: ID,
        agent_id: u64,
    }

    /// Emitted on the atomic path: the gate passed and the budget was debited.
    public struct SpendApproved has copy, drop {
        policy_id: ID,
        agent: address,
        amount: u64,
        recipient: address,
        window_spent: u64,
        nonce: u64,
    }

    /// Emitted when an approval proof capability is minted.
    public struct ApprovalProofIssued has copy, drop {
        policy_id: ID,
        proof_id: ID,
        agent_id: u64,
        amount: u64,
        recipient: address,
        expires_at_ms: u64,
        nonce: u64,
    }

    /// Emitted when a proof is burned at settlement.
    public struct ApprovalProofConsumed has copy, drop {
        policy_id: ID,
        proof_id: ID,
        amount: u64,
        recipient: address,
    }

    /// Emitted when an expired proof is destroyed.
    public struct ApprovalProofExpired has copy, drop {
        policy_id: ID,
        proof_id: ID,
    }

    /// Creates the governance cap and gives it to the publisher.
    fun init(ctx: &mut TxContext) {
        transfer::public_transfer(AdminCap { id: object::new(ctx) }, ctx.sender());
    }

    // ---------- Admin configuration ----------

    /// Creates and shares a policy. Admin only. `owner` is recorded as the
    /// caller, which enables the owner-gated pause paths below.
    public fun create_policy<T>(
        _admin: &AdminCap,
        agent: address,
        max_per_tx: u64,
        max_daily: u64,
        whitelist_required: bool,
        clock: &Clock,
        ctx: &mut TxContext,
    ) {
        assert!(agent != @0x0, EZeroAddress);
        assert!(max_per_tx > 0, EExceedsPerTx);
        assert!(max_per_tx <= max_daily, EExceedsDaily);

        let now = clock.timestamp_ms();
        let policy = SpendingPolicy<T> {
            id: object::new(ctx),
            owner: ctx.sender(),
            agent,
            agent_identity_id: 0,
            identity_bound: false,
            max_per_tx,
            max_daily,
            total_spent: 0,
            window_start_ms: if (now > DAY_MS) now - DAY_MS else 0,
            window_spent: 0,
            recent_spends: vector[],
            allowed_recipients: vector[],
            whitelist_required,
            paused: false,
            paused_by_admin: false,
            revoked: false,
            nonce: 0,
        };
        event::emit(PolicyCreated {
            policy_id: object::id(&policy),
            owner: policy.owner,
            agent,
            max_per_tx,
            max_daily,
            whitelist_required,
        });
        transfer::share_object(policy);
    }

    /// Binds a policy to an agent identity. Admin only, one identity per policy.
    ///
    /// This is what makes the identity kill switch meaningful: the policy stores
    /// the identity's id, so an attacker cannot register a fresh active identity
    /// for the same agent address and use it to bypass a revocation.
    public fun bind_identity<T>(
        _admin: &AdminCap,
        policy: &mut SpendingPolicy<T>,
        identity: &AgentIdentity,
        ctx: &TxContext,
    ) {
        assert!(!policy.revoked, EPolicyRevoked);
        assert!(
            agent_identity::owner_of(identity) == policy.owner,
            EIdentityOwnerMismatch,
        );
        assert!(
            !policy.identity_bound
                || policy.agent_identity_id == agent_identity::agent_id(identity),
            EAlreadyBound,
        );
        assert!(identity.agent_of() == policy.agent, EIdentityMismatch);
        // Aborts with agent_identity's EAgentRevoked: a revoked identity can
        // never be bound, and therefore can never receive an approval.
        agent_identity::assert_active(identity);

        policy.agent_identity_id = agent_identity::agent_id(identity);
        policy.identity_bound = true;

        event::emit(IdentityBound {
            policy_id: object::id(policy),
            agent_id: policy.agent_identity_id,
        });
    }

    /// Adds a recipient to the allowlist. Admin only. Duplicates are ignored so a
    /// replayed configuration transaction cannot inflate the allowlist.
    public fun add_recipient<T>(
        _admin: &AdminCap,
        policy: &mut SpendingPolicy<T>,
        recipient: address,
    ) {
        assert!(!policy.revoked, EPolicyRevoked);
        assert!(recipient != @0x0, EZeroAddress);
        if (policy.allowed_recipients.contains(&recipient)) return;
        assert!(
            policy.allowed_recipients.length() < MAX_RECIPIENTS,
            ETooManyRecipients,
        );
        policy.allowed_recipients.push_back(recipient);
        event::emit(RecipientAdded {
            policy_id: object::id(policy),
            recipient,
            allowlist_size: policy.allowed_recipients.length(),
        });
    }

    /// Removes a recipient from the allowlist. Admin only. Order is not preserved.
    public fun remove_recipient<T>(
        _admin: &AdminCap,
        policy: &mut SpendingPolicy<T>,
        recipient: address,
    ) {
        assert!(!policy.revoked, EPolicyRevoked);
        let (found, index) = policy.allowed_recipients.index_of(&recipient);
        if (found) {
            policy.allowed_recipients.swap_remove(index);
            event::emit(RecipientRemoved {
                policy_id: object::id(policy),
                recipient,
                allowlist_size: policy.allowed_recipients.length(),
            });
        };
    }

    /// Updates limits. Admin only. Re-validates the per_tx <= daily invariant and
    /// refuses to run on a revoked policy (a kill switch must not be reversible
    /// by resetting limits).
    public fun set_limits<T>(
        _admin: &AdminCap,
        policy: &mut SpendingPolicy<T>,
        max_per_tx: u64,
        max_daily: u64,
    ) {
        assert!(!policy.revoked, EPolicyRevoked);
        assert!(max_per_tx > 0, EExceedsPerTx);
        assert!(max_per_tx <= max_daily, EExceedsDaily);
        policy.max_per_tx = max_per_tx;
        policy.max_daily = max_daily;
        event::emit(LimitsUpdated {
            policy_id: object::id(policy),
            max_per_tx,
            max_daily,
        });
    }

    /// IRREVERSIBLE kill switch. Admin only. Zeroes the limits and latches
    /// `revoked`, so no later transaction can restore spending.
    public fun revoke<T>(_admin: &AdminCap, policy: &mut SpendingPolicy<T>) {
        if (policy.revoked) return;
        policy.revoked = true;
        policy.max_daily = 0;
        policy.max_per_tx = 0;
        event::emit(PolicyRevoked {
            policy_id: object::id(policy),
            agent: policy.agent,
        });
    }

    /// Reversible freeze. Admin only. Limits are untouched, so resuming needs no
    /// reconfiguration.
    public fun pause_policy<T>(_admin: &AdminCap, policy: &mut SpendingPolicy<T>) {
        pause_internal(policy, true);
    }

    /// Reversible freeze, callable by the policy owner recorded at creation.
    /// AdminCap remains the canonical governor; this path exists so an owner
    /// whose cap is held by a custody/multi-sig can still stop spending.
    public fun pause_policy_as_owner<T>(
        policy: &mut SpendingPolicy<T>,
        ctx: &TxContext,
    ) {
        assert!(ctx.sender() == policy.owner, ENotOwner);
        // TRSLSCA-3: re-pausing used to overwrite `paused_by_admin` with false,
        // so the owner could clear an admin pause and then lift it. Fail closed:
        // the owner may not touch a policy that the admin paused.
        assert!(!policy.paused_by_admin, EPausedByAdmin);
        pause_internal(policy, false);
    }

    /// Resumes a paused policy. Admin only. Refuses on a revoked policy.
    public fun unpause_policy<T>(_admin: &AdminCap, policy: &mut SpendingPolicy<T>) {
        assert!(!policy.revoked, EPolicyRevoked);
        policy.paused = false;
        policy.paused_by_admin = false;
        event::emit(PolicyUnpaused {
            policy_id: object::id(policy),
        });
    }

    /// Resumes a paused policy. Owner path, with one extra restriction:
    /// TRSLSCA-3: the owner cannot lift a pause that the admin set. Only the
    /// admin cap can resume an admin pause.
    public fun unpause_policy_as_owner<T>(
        policy: &mut SpendingPolicy<T>,
        ctx: &TxContext,
    ) {
        assert!(ctx.sender() == policy.owner, ENotOwner);
        assert!(!policy.paused_by_admin, EPausedByAdmin);
        assert!(!policy.revoked, EPolicyRevoked);
        policy.paused = false;
        event::emit(PolicyUnpaused {
            policy_id: object::id(policy),
        });
    }

    fun pause_internal<T>(policy: &mut SpendingPolicy<T>, by_admin: bool) {
        assert!(!policy.revoked, EPolicyRevoked);
        policy.paused = true;
        policy.paused_by_admin = by_admin;
        event::emit(PolicyPaused {
            policy_id: object::id(policy),
        });
    }

    // ---------- Settlement path 1: atomic gate ----------

    /// Validates the spend and debits the budget. MUST be called in the same PTB
    /// as the transfer: if it aborts, the payment reverts with it.
    ///
    /// Signature is unchanged from the frozen client contract
    /// (`firewall/src/sui/contracts.ts:123`), which is why this path checks the
    /// policy's own controls only. Use `check_and_update_with_identity` when the
    /// identity kill switch must also be enforced on-chain.
    ///
    /// TRSLSCA-4: once a policy is bound to an identity, this gate would ignore
    /// that identity's kill switch, so it now fails closed and points the caller
    /// to `check_and_update_with_identity`.
    public fun check_and_update<T>(
        policy: &mut SpendingPolicy<T>,
        amount: u64,
        recipient: address,
        clock: &Clock,
        ctx: &TxContext,
    ) {
        assert!(ctx.sender() == policy.agent, ENotAgent);
        assert!(!policy.identity_bound, EIdentityRequired);
        validate_and_debit(policy, amount, recipient, clock);
    }

    /// Identity-aware variant of `check_and_update`: the same controls plus the
    /// identity kill switch and the policy/identity binding. Recommended entry
    /// point for the Q1 2027 integration; requires no further `.move` change.
    public fun check_and_update_with_identity<T>(
        policy: &mut SpendingPolicy<T>,
        identity: &AgentIdentity,
        amount: u64,
        recipient: address,
        clock: &Clock,
        ctx: &TxContext,
    ) {
        assert!(ctx.sender() == policy.agent, ENotAgent);
        assert_identity_binding(policy, identity);
        validate_and_debit(policy, amount, recipient, clock);
    }

    // ---------- Settlement path 2: approval proof capability ----------

    /// Issues an `ApprovalProof` after every control passes: sender is the
    /// policy's agent, policy not revoked/paused, identity bound and active,
    /// amount within per-tx and daily limits, recipient allowlisted.
    ///
    /// The budget is debited at issuance, so an unused proof cannot be used to
    /// double-spend the window. An expired proof does not refund the budget: the
    /// policy fails closed instead of returning capacity.
    ///
    /// The caller owns the returned proof and must either transfer it to the
    /// settlement service or burn it with `consume_approval_proof` in the same PTB.
    public fun generate_approval_proof<T>(
        policy: &mut SpendingPolicy<T>,
        identity: &AgentIdentity,
        amount: u64,
        recipient: address,
        validity_ms: u64,
        clock: &Clock,
        ctx: &mut TxContext,
    ): ApprovalProof {
        assert!(ctx.sender() == policy.agent, ENotAgent);
        // TRSLSCA-1: the caller may not pick an unbounded lifetime.
        assert!(
            validity_ms > 0 && validity_ms <= MAX_PROOF_VALIDITY_MS,
            EValidityTooLong,
        );
        // KILL SWITCH: assert_active aborts with EAgentRevoked (2) in agent_identity.
        assert_identity_binding(policy, identity);
        validate_and_debit(policy, amount, recipient, clock);

        let now = clock.timestamp_ms();
        policy.nonce = policy.nonce + 1;

        let proof = ApprovalProof {
            id: object::new(ctx),
            policy_id: object::id(policy),
            policy_nonce: policy.nonce,
            agent_id: policy.agent_identity_id,
            agent: ctx.sender(),
            amount,
            recipient,
            issued_at_ms: now,
            expires_at_ms: now + validity_ms,
        };
        event::emit(ApprovalProofIssued {
            policy_id: object::id(policy),
            proof_id: object::id(&proof),
            agent_id: policy.agent_identity_id,
            amount,
            recipient,
            expires_at_ms: proof.expires_at_ms,
            nonce: policy.nonce,
        });
        proof
    }

    /// Burns a proof at settlement. Single use is enforced by the type system:
    /// the object is destroyed, so the same proof can never be presented twice.
    ///
    /// TRSLSCA-1: settlement re-reads the live policy and identity. A proof minted
    /// before a kill switch tripped cannot be settled after it.
    public fun consume_approval_proof<T>(
        policy: &SpendingPolicy<T>,
        identity: &AgentIdentity,
        proof: ApprovalProof,
        clock: &Clock,
    ) {
        assert!(proof.policy_id == object::id(policy), EIdentityMismatch);
        assert!(!policy.revoked, EPolicyRevoked);
        assert!(!policy.paused, EPolicyPaused);
        assert!(proof.agent_id == agent_identity::agent_id(identity), EIdentityMismatch);
        agent_identity::assert_active(identity);
        assert!(clock.timestamp_ms() <= proof.expires_at_ms, EProofExpired);
        event::emit(ApprovalProofConsumed {
            policy_id: proof.policy_id,
            proof_id: object::id(&proof),
            amount: proof.amount,
            recipient: proof.recipient,
        });
        let ApprovalProof {
            id,
            policy_id: _,
            policy_nonce: _,
            agent_id: _,
            agent: _,
            amount: _,
            recipient: _,
            issued_at_ms: _,
            expires_at_ms: _,
        } = proof;
        object::delete(id);
    }

    /// Destroys an expired proof so it cannot leak an object forever.
    /// Refuses to destroy a proof that is still valid.
    public fun expire_approval_proof(proof: ApprovalProof, clock: &Clock) {
        assert!(clock.timestamp_ms() > proof.expires_at_ms, EProofExpired);
        event::emit(ApprovalProofExpired {
            policy_id: proof.policy_id,
            proof_id: object::id(&proof),
        });
        let ApprovalProof {
            id,
            policy_id: _,
            policy_nonce: _,
            agent_id: _,
            agent: _,
            amount: _,
            recipient: _,
            issued_at_ms: _,
            expires_at_ms: _,
        } = proof;
        object::delete(id);
    }

    /// Hands a proof to the settlement service. TRSLSCA-2: the proof is now
    /// `store`, so it can leave the minting PTB through this explicit path
    /// instead of being stuck in the transaction that created it.
    public fun transfer_approval_proof(proof: ApprovalProof, to: address) {
        transfer::transfer(proof, to);
    }

    // ---------- Internal validation ----------

    /// TRSLSCA-8: strict rolling 24h window.
    ///
    /// Every accepted spend is stored with its timestamp. The budget is the sum
    /// of the spends whose timestamp is inside `(now - 24h, now]`, and entries
    /// that leave that range are dropped. A spend therefore counts for a full
    /// 24 hours after it happens, so no group of spends less than 24 hours apart
    /// can exceed `max_daily`, wherever the old fixed-window boundary fell.
    ///
    /// This closes the `t = DAY - 1 ms` / `t = 2 * DAY - 2 s` bypass: the old
    /// prorated carry rounded down to zero there and released the whole budget.
    fun roll_window<T>(policy: &mut SpendingPolicy<T>, now: u64) {
        let mut i = 0;
        let mut rolling = 0u64;
        while (i < policy.recent_spends.length()) {
            let at_ms = policy.recent_spends[i].at_ms;
            // `now < at_ms` cannot happen with Sui's Clock. Count such an entry
            // anyway, so a clock anomaly fails closed instead of freeing budget.
            let in_window = at_ms > now || now - at_ms < DAY_MS;
            if (in_window) {
                rolling = rolling + policy.recent_spends[i].amount;
                i = i + 1;
            } else {
                policy.recent_spends.remove(i);
            }
        };
        policy.window_spent = rolling;
        policy.window_start_ms = if (now > DAY_MS) now - DAY_MS else 0;
    }

    /// TRSLSCA-8: appends a spend to the rolling ledger and keeps it bounded.
    /// At `MAX_SPEND_ENTRIES` the two front entries merge into one that keeps
    /// the NEWER timestamp, so the merged amount counts at least as long as its
    /// parts. That over-counts, never under-counts: the merge may deny a spend,
    /// it can never allow one that the exact ledger denies.
    fun record_spend<T>(policy: &mut SpendingPolicy<T>, now: u64, amount: u64) {
        policy.recent_spends.push_back(SpendEntry { at_ms: now, amount });
        if (policy.recent_spends.length() > MAX_SPEND_ENTRIES) {
            let SpendEntry { at_ms: first_at, amount: first_amount } =
                policy.recent_spends.remove(0);
            let SpendEntry { at_ms: second_at, amount: second_amount } =
                policy.recent_spends.remove(0);
            let at_ms = if (first_at > second_at) first_at else second_at;
            policy.recent_spends.insert(SpendEntry {
                at_ms,
                amount: first_amount + second_amount,
            }, 0);
        }
    }

    /// Shared control flow for both settlement paths. Order matters: cheap state
    /// asserts first, then budget, then allowlist.
    fun validate_and_debit<T>(
        policy: &mut SpendingPolicy<T>,
        amount: u64,
        recipient: address,
        clock: &Clock,
    ) {
        assert!(!policy.revoked, EPolicyRevoked);
        assert!(!policy.paused, EPolicyPaused);
        assert!(amount > 0, EInvalidAmount);
        assert!(recipient != @0x0, EZeroAddress);

        // Roll the daily window before checking the budget.
        let now = clock.timestamp_ms();
        roll_window(policy, now);

        assert!(amount <= policy.max_per_tx, EExceedsPerTx);
        // Subtraction form: `window_spent <= max_daily` is an invariant, so this
        // can never underflow and the old `window_spent + amount` overflow is gone.
        assert!(policy.window_spent <= policy.max_daily, EExceedsDaily);
        assert!(amount <= policy.max_daily - policy.window_spent, EExceedsDaily);

        if (policy.whitelist_required) {
            assert!(
                policy.allowed_recipients.contains(&recipient),
                ERecipientNotAllowed,
            );
        };

        // TRSLSCA-7: explicit overflow guard before the lifetime sum grows.
        assert!(
            policy.total_spent <= 0xFFFF_FFFF_FFFF_FFFF - amount,
            ESpendOverflow,
        );
        // TRSLSCA-8: record the spend with its timestamp; `window_spent` after
        // `roll_window` is the exact in-window sum, so adding keeps it exact.
        record_spend(policy, now, amount);
        policy.window_spent = policy.window_spent + amount;
        policy.total_spent = policy.total_spent + amount;

        event::emit(SpendApproved {
            policy_id: object::id(policy),
            agent: policy.agent,
            amount,
            recipient,
            window_spent: policy.window_spent,
            nonce: policy.nonce,
        });
    }

    /// Enforces the policy/identity binding and the identity kill switch.
    fun assert_identity_binding<T>(policy: &SpendingPolicy<T>, identity: &AgentIdentity) {
        assert!(policy.identity_bound, EIdentityNotBound);
        assert!(
            agent_identity::agent_id(identity) == policy.agent_identity_id,
            EIdentityMismatch,
        );
        assert!(agent_identity::agent_of(identity) == policy.agent, EIdentityMismatch);
        // Kill switch. Must stay last so a revoked agent always aborts here.
        agent_identity::assert_active(identity);
    }

    // ---------- Views ----------

    public fun max_per_tx<T>(policy: &SpendingPolicy<T>): u64 { policy.max_per_tx }
    public fun max_daily<T>(policy: &SpendingPolicy<T>): u64 { policy.max_daily }
    public fun window_spent<T>(policy: &SpendingPolicy<T>): u64 { policy.window_spent }
    public fun total_spent<T>(policy: &SpendingPolicy<T>): u64 { policy.total_spent }
    public fun agent_of<T>(policy: &SpendingPolicy<T>): address { policy.agent }
    public fun owner_of<T>(policy: &SpendingPolicy<T>): address { policy.owner }
    public fun is_paused<T>(policy: &SpendingPolicy<T>): bool { policy.paused }
    public fun is_revoked<T>(policy: &SpendingPolicy<T>): bool { policy.revoked }
    public fun identity_bound<T>(policy: &SpendingPolicy<T>): bool { policy.identity_bound }
    public fun agent_identity_id<T>(policy: &SpendingPolicy<T>): u64 {
        policy.agent_identity_id
    }
    public fun nonce<T>(policy: &SpendingPolicy<T>): u64 { policy.nonce }
    public fun window_start_ms<T>(policy: &SpendingPolicy<T>): u64 { policy.window_start_ms }
    public fun whitelist<T>(policy: &SpendingPolicy<T>): vector<address> {
        policy.allowed_recipients
    }
    public fun whitelist_contains<T>(policy: &SpendingPolicy<T>, r: &address): bool {
        policy.allowed_recipients.contains(r)
    }

    // Proof views.
    public fun proof_amount(proof: &ApprovalProof): u64 { proof.amount }
    public fun proof_recipient(proof: &ApprovalProof): address { proof.recipient }
    public fun proof_agent_id(proof: &ApprovalProof): u64 { proof.agent_id }
    public fun proof_policy_id(proof: &ApprovalProof): ID { proof.policy_id }
    public fun proof_expires_at_ms(proof: &ApprovalProof): u64 { proof.expires_at_ms }
    /// TRSLSCA-1: validity includes the live policy and identity state, not only
    /// the expiry time. This view returns `false` where settlement aborts.
    public fun proof_is_valid<T>(
        policy: &SpendingPolicy<T>,
        identity: &AgentIdentity,
        proof: &ApprovalProof,
        clock: &Clock,
    ): bool {
        proof.policy_id == object::id(policy)
            && !policy.revoked
            && !policy.paused
            && proof.agent_id == agent_identity::agent_id(identity)
            && agent_identity::is_agent_active(identity)
            && clock.timestamp_ms() <= proof.expires_at_ms
    }

    // ---------- Test support ----------
    // The test runner does not execute `init` (DECISIONS.md D9).
    #[test_only]
    public fun mint_admin_for_testing(ctx: &mut TxContext): AdminCap {
        AdminCap { id: object::new(ctx) }
    }

    /// Seeds the two running totals. Production paths can only grow
    /// `total_spent`, so they cannot reach the TRSLSCA-7 guard in a test.
    /// Note: the rolling ledger is authoritative for `window_spent`, so the next
    /// `roll_window` recomputes it from `recent_spends`.
    #[test_only]
    public fun set_totals_for_testing<T>(
        policy: &mut SpendingPolicy<T>,
        total_spent: u64,
        window_spent: u64,
    ) {
        policy.total_spent = total_spent;
        policy.window_spent = window_spent;
    }

    #[test_only]
    public fun share_policy_for_testing<T>(
        admin: &AdminCap,
        agent: address,
        max_per_tx: u64,
        max_daily: u64,
        whitelist_required: bool,
        clock: &Clock,
        ctx: &mut TxContext,
    ) {
        create_policy<T>(
            admin, agent, max_per_tx, max_daily, whitelist_required, clock, ctx,
        )
    }

    // ----------
    // Tests: contracts/agent_firewall/tests/spending_policy_tests.move
    // ----------
}
