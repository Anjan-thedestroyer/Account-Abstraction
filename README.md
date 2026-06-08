# CompanyAccount + CompanyPaymaster — ERC-4337 Multi-Shareholder Smart Account System

A two-contract ERC-4337 system: a **smart account** that enforces majority-shareholder approval for every transaction, paired with a **paymaster** that sponsors its gas so shareholders never need ETH in their EOA wallets.

---

## Table of Contents

- [System Overview](#system-overview)
- [CompanyAccount](#companyaccount)
  - [How Validation Works](#how-validation-works)
  - [Threshold Examples](#threshold-examples)
- [CompanyPaymaster](#companypaymaster)
  - [How Sponsorship Works](#how-sponsorship-works)
- [Architecture Diagram](#architecture-diagram)
- [Getting Started](#getting-started)
  - [Prerequisites](#prerequisites)
  - [Install](#install)
  - [Environment Variables](#environment-variables)
  - [Deploy](#deploy)
- [Deposit Management](#deposit-management)
- [Integrating with UserOperations](#integrating-with-useroperations)
  - [Encoding Signatures](#encoding-signatures)
  - [Setting paymasterAndData](#setting-paymasteranddata)
- [Security Considerations](#security-considerations)
- [Known Limitations](#known-limitations)
- [License](#license)

---

## System Overview

| Contract | Role |
|---|---|
| `CompanyAccount` | ERC-4337 smart account. Executes calls only when signers collectively hold > 50% of shares. |
| `CompanyPaymaster` | ERC-4337 paymaster. Sponsors gas for `CompanyAccount` UserOperations from its EntryPoint deposit. |

Together they let a company operate an on-chain treasury where:
- **No single shareholder** can act unilaterally (unless they hold > 50%).
- **No shareholder needs ETH** in their signing wallet — the paymaster covers gas.
- **All execution** flows through the canonical ERC-4337 EntryPoint, keeping the system composable and auditable.

---

## CompanyAccount

An ERC-4337 smart account built on `eth-infinitism/account-abstraction` `BaseAccount`. Shareholder addresses and share weights are registered at construction and are **immutable**.

### How Validation Works

1. The EntryPoint calls `validateUserOp` with a `PackedUserOperation`.
2. `userOp.signature` must be `abi.encode(bytes[] memory signatures)` — an array of 65-byte ECDSA signatures.
3. Each signature is recovered against the EIP-191 personal-sign digest of `userOpHash`.
4. Duplicate signers are rejected.
5. Every recovered signer must have `shares[signer] > 0`; unknown addresses cause immediate failure.
6. If the sum of recovered signers' shares is **strictly greater than** `totalShares / 2`, the operation is approved.

### Threshold Examples

| Shareholders | Shares | Passes when... |
|---|---|---|
| Alice 60, Bob 30, Carol 10 | 100 | Alice alone (60 > 50) **or** Bob + Carol (40 > 50) |
| Alice 50, Bob 50 | 100 | **Both** must sign — 50 is not > 50 |
| Alice 34, Bob 33, Carol 33 | 100 | Any two shareholders |

---

## CompanyPaymaster

An ERC-4337 paymaster built on `BasePaymaster`. Maintains an ETH deposit at the EntryPoint and uses it to pay gas for any UserOperation sent by `CompanyAccount`. All other senders are rejected at validation time.

### How Sponsorship Works

1. A bundler sees a UserOperation with `paymasterAndData = abi.encodePacked(paymasterAddress)`.
2. The EntryPoint calls `_validatePaymasterUserOp`.
3. `sender == companyAccount` → returns `("", 0)` — approved.
4. Any other sender → reverts — bundler drops the operation, no deposit consumed.
5. On success, the EntryPoint deducts actual gas cost from the paymaster's deposit.

---

## Architecture Diagram

```
  Shareholders (EOAs — no ETH required)
       │  sign userOpHash
       ▼
  Bundler / Alto / Stackup
       │  PackedUserOperation {
       │    sender:           CompanyAccount,
       │    signature:        abi.encode(bytes[]{sig1, sig2, ...}),
       │    paymasterAndData: abi.encodePacked(CompanyPaymaster)
       │  }
       ▼
┌─────────────────────────────────────────────┐
│              EntryPoint v0.7                │
│  0x0000000071727De22E5E9d8BAf0edAc6f37da032 │
│                                             │
│  1. account.validateUserOp()                │
│     └─ _validateSignature()                 │
│        ├─ decode bytes[] sigs               │
│        ├─ ECDSA.recover each               │
│        ├─ reject duplicates / non-holders  │
│        └─ approvedShares > totalShares/2?  │
│                                             │
│  2. paymaster.validatePaymasterUserOp()     │
│     └─ sender == companyAccount? ✓          │
│                                             │
│  3. account.execute(target, value, data)    │
│     gas charged to paymaster deposit        │
└───────────┬─────────────────────────────────┘
            │ call
            ▼
       target contract
```

---

## Getting Started

### Prerequisites

- [Foundry](https://getfoundry.sh/) (`forge`, `cast`, `anvil`) ≥ 0.2
- An RPC endpoint (Alchemy, Infura, or a local Anvil fork)
- ETH in the deployer wallet for deployment gas + optional paymaster deposit

### Install

```bash
git clone <your-repo-url>
cd company-account
forge install
```

`remappings.txt` / `foundry.toml` should include:

```
account-abstraction/=lib/account-abstraction/
@openzeppelin/=lib/openzeppelin-contracts/
```

### Environment Variables

Copy `.env.example` to `.env`:

```env
# Required
PRIVATE_KEY=0xYOUR_DEPLOYER_PRIVATE_KEY

# Optional — defaults shown
ENTRY_POINT_ADDRESS=0x0000000071727De22E5E9d8BAf0edAc6f37da032
PAYMASTER_OWNER=              # defaults to deployer
INITIAL_DEPOSIT_ETH=0.1       # ETH deposited into EntryPoint for paymaster at deploy time

# Optional — override default 60/40 example shareholders
SHAREHOLDERS=0xAlice,0xBob,0xCarol
SHARES=60,30,10
```

> **Never commit `.env`.** Add it to `.gitignore`.

### Deploy

The single script deploys both contracts in one broadcast.

**Dry run (simulate only):**
```bash
source .env
forge script script/DeployCompanyAccount.s.sol --rpc-url $RPC_URL -vvvv
```

**Live broadcast + Etherscan verification:**
```bash
forge script script/DeployCompanyAccount.s.sol \
  --rpc-url $RPC_URL \
  --broadcast \
  --verify \
  --etherscan-api-key $ETHERSCAN_API_KEY \
  -vvvv
```

**Local Anvil fork:**
```bash
anvil --fork-url $RPC_URL &
forge script script/DeployCompanyAccount.s.sol \
  --rpc-url http://127.0.0.1:8545 --broadcast
```

**Expected console output:**
```
=== CompanyAccount + CompanyPaymaster Deployment ===
Deployer        : 0xYourAddress
EntryPoint      : 0x0000000071727De22E5E9d8BAf0edAc6f37da032
Paymaster owner : 0xYourAddress
Shareholders    : 2
  [0] 0xAlice => shares: 60
  [1] 0xBob   => shares: 40
Initial deposit : 100000000000000000 wei

--- Deployed ---
CompanyAccount  : 0xAAAA...
  Total shares  : 100
CompanyPaymaster: 0xBBBB...
  EP deposit    : 100000000000000000 wei
```

---

## Deposit Management

The paymaster must maintain a positive EntryPoint deposit. If it runs dry, all UserOperations will be rejected by bundlers.

**Check current deposit:**
```bash
cast call $PAYMASTER_ADDRESS "getDeposit()" --rpc-url $RPC_URL
```

**Top up via EntryPoint:**
```bash
cast send $ENTRY_POINT_ADDRESS \
  "depositTo(address)" $PAYMASTER_ADDRESS \
  --value 0.1ether \
  --rpc-url $RPC_URL \
  --private-key $PRIVATE_KEY
```

**Send ETH to paymaster then deposit (two-step):**
```bash
# Step 1 — fund the contract
cast send $PAYMASTER_ADDRESS --value 0.1ether --rpc-url $RPC_URL --private-key $PRIVATE_KEY

# Step 2 — forward to EntryPoint deposit (owner only, uses inherited BasePaymaster.deposit())
cast send $PAYMASTER_ADDRESS "deposit()" --rpc-url $RPC_URL --private-key $OWNER_KEY
```

> ETH sent via `receive()` is held at contract level and is **not** automatically forwarded to the EntryPoint deposit.

**Withdraw deposit (owner only):**
```bash
cast send $PAYMASTER_ADDRESS \
  "withdrawTo(address,uint256)" $RECIPIENT $AMOUNT_WEI \
  --rpc-url $RPC_URL \
  --private-key $OWNER_KEY
```

---

## Integrating with UserOperations

### Encoding Signatures

```typescript
import { encodeAbiParameters, parseAbiParameters } from "viem";

// Each required shareholder signs the userOpHash (EIP-191 personal sign)
const sig1 = await alice.signMessage({ message: { raw: userOpHash } });
const sig2 = await bob.signMessage({ message: { raw: userOpHash } });

// ABI-encode as bytes[]
const signature = encodeAbiParameters(
  parseAbiParameters("bytes[]"),
  [[sig1, sig2]]
);
```

### Setting paymasterAndData

```typescript
import { encodePacked } from "viem";

const paymasterAndData = encodePacked(
  ["address"],
  [PAYMASTER_ADDRESS]
);

const userOp = {
  sender:           COMPANY_ACCOUNT_ADDRESS,
  signature,
  paymasterAndData,
  // ... nonce, callData, gasLimits, etc.
};

await bundlerClient.sendUserOperation(userOp);
```

No additional data is required in `paymasterAndData` beyond the address — the paymaster performs no off-chain signature verification.

---

## Security Considerations

| Risk | Notes |
|---|---|
| Immutable shareholders | If a shareholder key is compromised, re-deploy `CompanyAccount` and transfer assets. |
| 50/50 split deadlock | With equal shares, **both** shareholders must sign (50 is not > 50). Verify your threshold before deploying. |
| Paymaster deposit drain | If `companyAccount` itself is compromised, the attacker controls gas too. The multisig structure is the primary defence. |
| Paymaster owner key | Controls deposit withdrawal. Use a hardware wallet or a separate multisig for `PAYMASTER_OWNER`. |
| No cost cap | A single large UserOperation can consume the entire deposit. Set bundler gas limits appropriately. |
| EntryPoint trust | Both contracts grant the EntryPoint unconditional execution rights. Only use the canonical, audited deployment. |
| Integer division | `totalShares / 2` truncates. With 101 total shares, the threshold is > 50 (i.e. ≥ 51). Always simulate your exact share distribution. |
| ETH in `receive()` not auto-deposited | Document this for ops teams to avoid confusion about available sponsorship balance. |

---

## Known Limitations

| Limitation | Implication |
|---|---|
| Shareholders immutable post-deploy | Re-deploy the account to rotate shareholders or adjust weights |
| Single `execute`, no `executeBatch` | Atomic multi-call requires extending the contract or using a batching target |
| O(n²) duplicate signer check | Fine for ≤ ~10 shareholders; refactor to a mapping for larger sets |
| Single whitelisted account in paymaster | Re-deploy the paymaster to change the sponsored account |
| No `postOp` logic in paymaster | No post-execution accounting, refunds, or ERC-20 reimbursement |

---

## License

MIT — see [LICENSE](./LICENSE).
