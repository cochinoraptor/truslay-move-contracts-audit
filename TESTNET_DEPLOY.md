# Testnet Deployment Guide — Truslay Agent Firewall

**Package:** `agent_firewall` (Sui Move 2024)
**Branch:** `pre-mainnet/hackenproof-notes`, built from tag `v1.0.0-audited` (`b51150c`)
**Status:** this document is post-audit hardening. It is **not** part of the audited tag
`v1.0.0-audited` and it changes no `.move` file.

This guide is for the Sui Testnet deployment. Use it to publish the package and to run the
1000-transaction stress test **before** Mainnet.

The commands were checked against Sui CLI `1.85.2-e36218779b8c` on Windows. Run all commands from
the repository root (`D:\freebuff\Truslay-Firewall-Mainnet`).

**Before you start:**

- `Move.toml` has `agent_firewall = "0x0"`. Keep it as is. Sui uses `0x0` to assign a new
  Package ID at publish time. Do not change this value.
- `Move.lock` pins the Sui framework to `framework/testnet`
  (`25e8dad32548bef9386a084f45e5ef233817d81b`). Keep the file.
- Keep one address for the whole test. The publisher address receives both `AdminCap` objects.

---

## 1. Switch to Testnet

```bash
sui client switch --env testnet
```

> **Note:** CLI `1.85.2` accepts `--env` on `sui client switch`. It does **not** accept
> `--network`. `sui client switch --network testnet` fails with
> `error: unexpected argument '--network' found`. Use `--env testnet`.

Check the active network and the active address:

```bash
sui client active-env
sui client active-address
```

`active-env` must print `testnet`. If the alias does not exist, run `sui client envs` to see the
alias list, or add it with `sui client new-env --alias testnet --rpc https://fullnode.testnet.sui.io:443`.

---

## 2. Request Testnet Gas

```bash
sui client faucet
```

The faucet uses the active address and the active network. Check that the gas arrived:

```bash
sui client balance
sui client gas
```

The faucet is rate limited. One request is enough for the publish and the start of the stress
test. If the balance is still zero, wait and run `sui client faucet` again.

---

## 3. Deploy to Testnet

```bash
sui client publish --gas-budget 500000000
```

The gas budget is 0.5 SUI (500,000,000 MIST). The command compiles the package, publishes it, and
runs the `init` function of each module.

**Save the full command output.** It contains the Transaction Digest, the `PackageID`, and the
list of created objects. You need these values in §4.

The publish creates these objects:

| Object | Kind | Where it goes |
|---|---|---|
| `spending_policy::AdminCap` | owned | transferred to the publisher address |
| `agent_identity::AdminCap` | owned | transferred to the publisher address |
| `agent_identity::AgentRegistry` | shared | shared object, id in the publish output |
| `mock_usdc` coin `mUSDC`: `CoinMetadata` and `TreasuryCap` | frozen | frozen at publish |
| `UpgradeCap` | owned | transferred to the publisher address |

**Notes:**

- There are **two** `AdminCap` objects, one in each module, with different powers. Record both
  ids separately. See `OPERATIONS.md` §1.
- `mock_usdc` is a test fixture. It is in `sources/`, so it is published with the package. Its
  `init` freezes the `TreasuryCap` and the `CoinMetadata`: after publish no one can mint
  `MOCK_USDC` and the total supply is zero. The package never takes a `Coin` input, so
  `MOCK_USDC` is still a valid type argument on Testnet. Do not use this module on Mainnet.
- In production, move the `AdminCap` objects and the `UpgradeCap` to a 3-of-5 multisig. See
  `OPERATIONS.md` §2.
- Linter warnings do not stop the publish. Only an error stops it.

---

## 4. Verify Deployment

### 4.1 Package ID

Look for `PackageID` in the publish output:

```text
Published tombstones: ...
Published objects:
  PackageID: 0x<package_id>
```

You can also read the publish transaction again:

```bash
sui client tx-block <TRANSACTION_DIGEST>
```

### 4.2 AdminCap object IDs

The two `AdminCap` objects are owned objects of the publisher address. List them:

```bash
sui client objects
```

Find the two entries with these types:

- `0x<package_id>::spending_policy::AdminCap`
- `0x<package_id>::agent_identity::AdminCap`

Copy the `ObjectID` of each one. For the full object detail of one id:

```bash
sui client object <ADMINCAP_OBJECT_ID>
```

For machine-readable output, use `sui client objects --json` and filter by type with `jq`.

### 4.3 Shared objects

Shared objects are **not** in `sui client objects` (they are not owned). Get them from the
publish output:

- `AgentRegistry` — type `0x<package_id>::agent_identity::AgentRegistry`, id in `SharedObjects`.

### 4.4 Record the values

Write these in the operations log before you start the stress test:

| Item | Value |
|---|---|
| Network | `testnet` |
| Transaction Digest | `0x...` |
| Package ID | `0x...` |
| `spending_policy::AdminCap` id | `0x...` |
| `agent_identity::AdminCap` id | `0x...` |
| `AgentRegistry` id | `0x...` |
| Publisher address | `0x...` |

Do **not** reuse any Testnet id on Mainnet. Mainnet has a new Package ID and new `AdminCap`
objects.

---

## 5. Stress Test Plan (1000 transactions)

Do this on Testnet only. Use a policy with small limits so all 1000 calls can pass inside the
24 h window, for example `max_per_tx = 1`, `max_daily = 1000`, `amount = 1`.

### 5.0 Setup (one time)

1. `register_agent(registry, agent, metadata_uri, clock)` — permissionless. Use the agent address.
2. `create_policy<MOCK_USDC>(spending_policy_admin_cap, agent, max_per_tx, max_daily, whitelist_required, clock)` — sends the `AdminCap`. `owner` becomes the sender.
3. `bind_identity<MOCK_USDC>(admin_cap, policy, identity, clock)` — the identity owner must equal
   the policy owner. After this, use `check_and_update_with_identity`: the plain
   `check_and_update` aborts with `EIdentityRequired` (15) on a bound policy.
4. `add_recipient<MOCK_USDC>(admin_cap, policy, recipient)` — needed only when
   `whitelist_required` is true.
5. Record the ids of the `SpendingPolicy` and the `AgentIdentity`.

### 5.1 Main loop

- [ ] Loop 1000 times: build one PTB per iteration with `check_and_update_with_identity` (atomic
      gate) or with `generate_approval_proof` + `consume_approval_proof` in the same PTB. The
      proof has `key` only, so it must be consumed in the PTB that creates it.
- [ ] Use a valid amount each time (for example `amount = 1`). Each accepted call debits the
      rolling 24 h window.
- [ ] Save the transaction digest of every iteration.

### 5.2 Latency

- [ ] Measure latency for each transaction: record the time before submit, and the time after
      the transaction reaches finality. Example: the time before the RPC call, and the time when
      the effects status is confirmed.
- [ ] Record the minimum, median and maximum latency, and the number of retries.
- [ ] Also record the total time for all 1000 transactions.

### 5.3 Kill switches (proofs must not survive them)

There are no pending proofs between transactions: the type system destroys the proof at the end
of its PTB. Test the kill switches in two ways.

- [ ] **Same PTB:** generate the proof, then in the same PTB pause the policy (or revoke the
      identity), then call `consume_approval_proof`. The transaction must abort with
      `EPolicyPaused` (5) or `EAgentRevoked` (2). No `ApprovalProofConsumed` event.
- [ ] **Across transactions:** between two calls, run `pause_policy` (or
      `pause_policy_as_owner`), then send a normal call. Both `generate_approval_proof` and
      `check_and_update_with_identity` must abort with `EPolicyPaused` (5).
- [ ] Repeat with `revoke_agent` (or `revoke_agent_as_owner`). Calls must abort with
      `EAgentRevoked` (2).
- [ ] Test the allowlist: issue a proof, then `remove_recipient` for a recipient that was
      allowlisted. A later proof for that recipient must abort with `ERecipientNotAllowed` (4).
      `consume_approval_proof` reads the live allowlist.
- [ ] Use a fresh identity and a fresh policy for each kill-switch case. Revocation is final.

### 5.4 False positives and false negatives

- [ ] **False positive (valid payment rejected):** a valid agent with an active identity, an
      unpaused policy, `amount <= max_per_tx`, and enough daily budget must succeed.
- [ ] **False negatives (invalid payment accepted):** each of these must fail, and must move no
      budget:
  - [ ] sender is not the agent — `ENotAgent` (1)
  - [ ] amount above `max_per_tx` — `EExceedsPerTx` (2)
  - [ ] amount above the remaining daily budget — `EExceedsDaily` (3)
  - [ ] recipient not allowlisted while `whitelist_required` is true — `ERecipientNotAllowed` (4)
  - [ ] zero amount — `EInvalidAmount` (7)
  - [ ] proof validity above 300,000 ms or zero — `EValidityTooLong` (14)
  - [ ] proof for another policy — `EIdentityMismatch` (11)
  - [ ] expired proof — `EProofExpired` (10)
  - [ ] `check_and_update` on a bound policy — `EIdentityRequired` (15)
- [ ] **Window boundary:** after the 24 h window passes, the same spends must succeed again. An
      abort must not change `window_spent` or `total_spent`.

### 5.5 End of the test

- [ ] Write the result: total sent, total accepted, total aborted, latency figures, and the list
      of digests.
- [ ] Check the emitted events (`PolicyCreated`, `SpendRecorded`, `ApprovalProofIssued`,
      `ApprovalProofConsumed`, `AgentRevoked`, ...) against the expected count.
- [ ] Stop if any invalid call is accepted. Do not continue to Mainnet until it is fixed.

---

## 6. Return to Mainnet

```bash
sui client switch --env mainnet
```

Check the active network, then confirm the address before any Mainnet action:

```bash
sui client active-env
sui client active-address
sui client balance
```

`active-env` must print `mainnet`.

> **Note:** CLI `1.85.2` accepts `--env` on `sui client switch`. It does **not** accept
> `--network`. `sui client switch --network mainnet` fails with
> `error: unexpected argument '--network' found`.

After the switch, every `sui client` command uses Mainnet. The Testnet Package ID, the Testnet
`AdminCap` ids and the Testnet `AgentRegistry` id do not exist on Mainnet. For a Mainnet publish,
follow this guide again from §3 and record the new ids.

---

*Document version 1.0 — branch `pre-mainnet/hackenproof-notes` (post-audit hardening, not part of
tag `v1.0.0-audited`). No `.move` file changed. Contract No. 23112026/01.*

---

## 7. Deployment Record (Testnet — Dec 15, 2026)

**Status:** ✅ Success  
**Epoch:** 1314  
**Network:** `testnet`  
**Transaction Digest:** `C4h2migWySWYDRCq2GBHMtSFhrDATySByk3GL9Z586b4`  
**Explorer URL:** https://suiexplorer.com/txblock/C4h2migWySWYDRCq2GBHMtSFhrDATySByk3GL9Z586b4?network=testnet  

| Item | ID |
|---|---|
| Package ID | `0xa199ecd00bba9286d9d5d0d63c75e161e8834c22a868a71439f9051257f2a60e` |
| `spending_policy::AdminCap` | `0x1b01f952526a503407feb609faf4e023833346cfb333fe8bf81db62e83753eec` |
| `agent_identity::AdminCap` | `0x925d82f9a8647c33ed0770b09171e28be086f0af73d46b78a08c3be1e85ee2c1` |
| `AgentRegistry` (Shared) | `0xa47e18254f3b5ec6a03a64fa1694ac51a02dfe706f3fb56ab3b0f83de855fe80` |
| `UpgradeCap` | `0x10d41a1a2d85fd7b0eacc946a5dcbc94ab142efe102a531c19794ef846c4396f` |
| Publisher Address | `0x6faab1a1e567ccd7af8e2e2b28fe27c6fc0ba177b92904e639ca2511f1f103b6` |

**Gas used:** 1,136,066,800 MIST (~1.136 SUI)  
- Storage Cost: 85,066,800 MIST  
- Computation Cost: 1,051,000,000 MIST  
- Storage Rebate: 0 MIST  

> **⚠️ WARNING:** These IDs are valid ONLY on Testnet. Do NOT reuse them on Mainnet. Mainnet will have a new Package ID and new AdminCap objects.
