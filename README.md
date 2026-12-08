# CompanyAccount + CompanyPaymaster — ERC-4337 Multi-Shareholder Smart Account

A two-contract ERC-4337 system that combines **share-weighted multisignature authorization** with **gas sponsorship**.

`CompanyAccount` is a smart account that executes transactions only when the signing shareholders collectively hold more than 50% of the company's shares.

`CompanyPaymaster` sponsors gas fees for the configured company account through its EntryPoint deposit, so shareholders do not need ETH in their individual wallets to authorize transactions.

Built with Solidity, Foundry, OpenZeppelin, and the ERC-4337 v0.7 account-abstraction implementation.

---

## Table of Contents

- [Overview](#overview)
- [Architecture](#architecture)
- [CompanyAccount](#companyaccount)
  - [Shareholder Authorization](#shareholder-authorization)
  - [Signature Validation](#signature-validation)
  - [Majority Threshold](#majority-threshold)
  - [Transaction Execution](#transaction-execution)
- [CompanyPaymaster](#companypaymaster)
  - [Sponsorship Validation](#sponsorship-validation)
  - [Deposit Management](#deposit-management)
- [Project Structure](#project-structure)
- [Getting Started](#getting-started)
  - [Prerequisites](#prerequisites)
  - [Installation](#installation)
  - [Configuration](#configuration)
- [Build and Testing](#build-and-testing)
- [Deployment](#deployment)
- [Interacting with the Contracts](#interacting-with-the-contracts)
  - [Signing UserOperations](#signing-useroperations)
  - [Encoding Shareholder Signatures](#encoding-shareholder-signatures)
  - [Encoding paymasterAndData](#encoding-paymasteranddata)
- [Security Considerations](#security-considerations)
- [Known Limitations](#known-limitations)
- [License](#license)

---

## Overview

| Component | Responsibility |
|---|---|
| `CompanyAccount` | ERC-4337 smart account with share-weighted multisignature authorization |
| `CompanyPaymaster` | Sponsors gas for UserOperations originating from the configured company account |
| `EntryPoint` | Validates and coordinates account and paymaster operations |
| Shareholders | Authorize transactions by signing the UserOperation hash |

### Key Features

- **Share-weighted authorization:** Approval depends on the combined share ownership of valid signers.
- **Strict majority requirement:** Signers must hold more than 50% of total shares.
- **Duplicate signature protection:** A shareholder cannot increase their voting weight by submitting the same signature multiple times.
- **Non-shareholder rejection:** Addresses without registered shares cannot authorize transactions.
- **ERC-4337 integration:** Operations are processed through the EntryPoint.
- **Gas sponsorship:** The paymaster sponsors eligible operations using its EntryPoint deposit.
- **Owner-controlled paymaster management:** The paymaster owner can manage deposits and withdraw funds.
- **Native ETH support:** The smart account can receive ETH and use its balance for unsponsored operations.

---

## Architecture

```text
             Shareholders (EOAs)
                     |
                     | Sign UserOperation hash
                     |
                     v
             Bundler / ERC-4337
                     |
                     | PackedUserOperation
                     v
        +---------------------------+
        |       EntryPoint v0.7     |
        |                           |
        |  1. Validate CompanyAccount
        |  2. Validate CompanyPaymaster
        |  3. Execute UserOperation
        |  4. Charge gas fees
        +---------------------------+
                |             |
                |             |
                v             v
       +----------------+  +----------------+
       | CompanyAccount |  | CompanyPaymaster|
       |                |  |                |
       | Shareholder    |  | Account        |
       | signature      |  | whitelist      |
       | validation     |  | validation     |
       |                |  |                |
       | Transaction    |  | EntryPoint     |
       | execution      |  | deposit        |
       +----------------+  +----------------+
                |
                | Execute target call
                v
          Target Contract
```

### Transaction Flow

1. Shareholders review and approve a proposed transaction.
2. Each participating shareholder signs the same UserOperation hash.
3. The signatures are ABI-encoded into the account's `signature` field.
4. The UserOperation is submitted to an ERC-4337 bundler.
5. The EntryPoint invokes `CompanyAccount.validateUserOp`.
6. The account recovers the signers and calculates their combined share ownership.
7. The operation is approved only if the signers hold a strict majority.
8. If sponsorship is requested, the EntryPoint validates `CompanyPaymaster`.
9. The account executes the requested transaction.
10. The EntryPoint settles the gas cost against the appropriate account or paymaster deposit.

---

## CompanyAccount

`CompanyAccount` is an ERC-4337 smart account built on the `BaseAccount` implementation from `eth-infinitism/account-abstraction`.

It implements share-weighted authorization, allowing multiple shareholders to collectively control a company's on-chain transactions.

### Shareholder Authorization

Shareholder addresses and their corresponding share weights are supplied during deployment.

The contract maintains:

```solidity
mapping(address => uint256) public shares;

uint256 public totalShares;
```

Each shareholder's voting weight corresponds to their registered share allocation.

The shareholder configuration is immutable after deployment. Changing shareholders or their share weights requires deploying a new account.

### Signature Validation

The account expects the `PackedUserOperation.signature` field to contain:

```solidity
abi.encode(bytes[] memory signatures)
```

Each entry is a 65-byte ECDSA signature.

Validation follows this process:

1. The EntryPoint calls `validateUserOp`.
2. The account calculates the expected EIP-191 signed digest from `userOpHash`.
3. The supplied `bytes[]` signatures are decoded.
4. Each signature is recovered to its signing address.
5. Duplicate signers are rejected.
6. Addresses without registered shares are rejected.
7. The shares of valid signers are accumulated.
8. The operation is approved only when:

```solidity
approvedShares > totalShares / 2
```

The comparison is deliberately strict. Exactly 50% ownership is not sufficient.

### Majority Threshold

Consider a company with the following share distribution:

| Shareholder | Shares | Ownership |
|---|---:|---:|
| Alice | 60 | 60% |
| Bob | 30 | 30% |
| Carol | 10 | 10% |
| **Total** | **100** | **100%** |

Examples:

| Signers | Combined shares | Result |
|---|---:|---|
| Alice | 60 | Approved |
| Bob + Carol | 40 | Rejected |
| Alice + Bob | 90 | Approved |
| Alice + Carol | 70 | Approved |
| Bob + Carol + Alice | 100 | Approved |

For an equal 50/50 distribution:

| Signers | Combined shares | Result |
|---|---:|---|
| Alice | 50 | Rejected |
| Bob | 50 | Rejected |
| Alice + Bob | 100 | Approved |

For an odd total of 101 shares, the minimum required approval is 51 shares:

```solidity
approvedShares > 101 / 2
```

Since integer division produces 50, at least 51 shares are required.

### Transaction Execution

The account exposes an EntryPoint-restricted execution function:

```solidity
execute(
    address target,
    uint256 value,
    bytes calldata data
)
```

Only the configured EntryPoint can call this function.

The account executes the requested target call with the specified ETH value and calldata.

This prevents shareholders from bypassing the ERC-4337 authorization process by directly calling the execution function.

The account also accepts native ETH through its receive function.

---

## CompanyPaymaster

`CompanyPaymaster` is a standalone ERC-4337 paymaster implementation.

It does not inherit from `BasePaymaster`. Instead, it implements the paymaster validation interface and manages its own interactions with the EntryPoint.

Its primary responsibility is to sponsor gas fees for one configured `CompanyAccount`.

### Sponsorship Validation

The paymaster stores the configured company account address.

During UserOperation validation:

1. The EntryPoint calls `validatePaymasterUserOp`.
2. The paymaster verifies that the caller is the configured EntryPoint.
3. It checks whether `userOp.sender` matches the configured company account.
4. If the sender matches, validation succeeds.
5. Any other sender is rejected.

The validation result for an eligible operation is:

```solidity
return ("", 0);
```

The empty context means no additional post-operation context is required.

The paymaster's `postOp` implementation does not perform additional accounting.

### Sponsorship Scope

| Operation sender | Paymaster result |
|---|---|
| Configured CompanyAccount | Accepted |
| Any other smart account | Rejected |
| Unrelated EOA | Rejected |

The paymaster's EntryPoint deposit is used to cover gas costs for accepted sponsored operations.

The paymaster owner is responsible for maintaining sufficient deposit balance.

---

## Project Structure

A typical Foundry project layout:

```text
company-account/
│
├── src/
│   ├── CompanyAccount.sol
│   └── CompanyPaymaster.sol
│
├── test/
│   └── AccountAbstraction.t.sol
│
├── script/
│   └── DeployCompanyAccount.s.sol
│
├── lib/
│   ├── account-abstraction/
│   ├── forge-std/
│   └── openzeppelin-contracts/
│
├── foundry.toml
├── remappings.txt
├── .env.example
├── .gitignore
└── README.md
```

---

## Getting Started

### Prerequisites

- [Foundry](https://getfoundry.sh/) — `forge`, `cast`, and `anvil`
- Git
- Solidity compiler compatible with `^0.8.28`
- An Ethereum RPC endpoint for testnet deployment
- Testnet ETH for deployment and contract interactions

### Installation

Clone the repository:

```bash
git clone <your-repository-url>
cd company-account
```

Install dependencies if they are not already installed:

```bash
forge install
```

The project uses the following core dependencies:

- `eth-infinitism/account-abstraction`
- `OpenZeppelin Contracts`
- `Foundry`

Ensure your remappings are configured appropriately:

```text
account-abstraction/=lib/account-abstraction/
@openzeppelin/=lib/openzeppelin-contracts/
forge-std/=lib/forge-std/src/
```

### Configuration

Create a `.env` file:

```bash
cp .env.example .env
```

Example environment configuration:

```env
PRIVATE_KEY=0xYOUR_PRIVATE_KEY
RPC_URL=YOUR_RPC_URL

ENTRY_POINT_ADDRESS=0x0000000071727De22E5E9d8BAf0edAc6f37da032

ETHERSCAN_API_KEY=YOUR_ETHERSCAN_API_KEY
```

Use the EntryPoint v0.7 address for networks where that deployment is available:

```text
0x0000000071727De22E5E9d8BAf0edAc6f37da032
```

Never commit private keys, API keys, or the `.env` file.

Add `.env` to `.gitignore`.

---

## Build and Testing

The project uses Foundry for compilation and automated testing.

### Build

```bash
forge build
```

### Run All Tests

```bash
forge test -vvv
```

### Run a Specific Test

```bash
forge test --match-test test_ValidateUserOp_SuccessWithAbsoluteMajority -vvv
```

### Run Fuzz Tests

```bash
forge test --match-test testFuzz_ValidateUserOp_OddShareTotals -vvv
```

### Format Solidity Files

```bash
forge fmt
```

### Test Coverage

```bash
forge coverage
```

### Test Categories

The test suite covers the following areas:

| Category | Coverage |
|---|---|
| Constructor | Initialization, invalid array lengths, zero addresses, duplicate shareholders |
| Access control | EntryPoint-only account execution and validation |
| Signature validation | Majority approval, insufficient shares, empty signatures |
| Signature security | Duplicate signers and non-shareholder rejection |
| Share thresholds | Odd share totals and strict majority calculation |
| Fuzz testing | Variable odd share totals and shareholder allocations |
| Paymaster validation | EntryPoint authorization and sender whitelist |
| Paymaster deposits | Depositing ETH into the EntryPoint |
| Paymaster withdrawals | Owner-only deposit and contract-balance withdrawals |
| Ownership | Ownership transfer and access control |
| Sponsored execution | End-to-end sponsored UserOperation |
| Unsponsored execution | Account-funded UserOperation |
| Execution failure | Target-call failure handling |
| ETH handling | Receiving native ETH |

**Note:** Run the tests against the exact dependency versions used by the project. A documented test category does not imply a test has passed in every environment.

---

## Deployment

Deploy the `CompanyAccount` and `CompanyPaymaster` using the project's deployment script, if included.

The deployment process requires:

1. An existing EntryPoint deployment on the target network.
2. A list of shareholder addresses.
3. The corresponding share allocations.
4. The paymaster owner address.
5. The configured company account address for the paymaster.

The total share allocation must be greater than zero, and shareholder addresses must be valid and unique.

### Deployment Example

For example, a company with three shareholders:

```solidity
address[] memory shareholders = new address[](3);
uint256[] memory shareAllocations = new uint256[](3);

shareholders[0] = alice;
shareholders[1] = bob;
shareholders[2] = carol;

shareAllocations[0] = 60;
shareAllocations[1] = 30;
shareAllocations[2] = 10;
```

The account is deployed with the EntryPoint and shareholder configuration:

```solidity
CompanyAccount account = new CompanyAccount(
    ENTRY_POINT_ADDRESS,
    shareholders,
    shareAllocations
);
```

The paymaster is then deployed with the EntryPoint, owner, and configured company account:

```solidity
CompanyPaymaster paymaster = new CompanyPaymaster(
    ENTRY_POINT,
    PAYMASTER_OWNER,
    address(account)
);
```

Use the exact constructor types defined in the source contracts when adapting the deployment script.

### Deployment Script

If your repository includes `script/DeployCompanyAccount.s.sol`, you can run:

```bash
source .env

forge script script/DeployCompanyAccount.s.sol \
  --rpc-url $RPC_URL \
  -vvvv
```

Broadcast the deployment:

```bash
forge script script/DeployCompanyAccount.s.sol \
  --rpc-url $RPC_URL \
  --broadcast \
  -vvvv
```

For contract verification, configure the relevant Foundry chain explorer settings and API key before using `--verify`.

---

## Deposit Management

The paymaster needs a sufficient deposit in the EntryPoint to sponsor UserOperations.

**Important:** The paymaster's contract ETH balance and its EntryPoint deposit are separate balances.

The contract exposes dedicated functions for managing the EntryPoint deposit:

- `depositToEntryPoint()`
- `withdrawFromEntryPoint()`
- `withdrawContractBalance()`

### Check the EntryPoint Deposit

The EntryPoint exposes `balanceOf(address)`:

```bash
cast call $ENTRY_POINT_ADDRESS \
  "balanceOf(address)(uint256)" \
  $PAYMASTER_ADDRESS \
  --rpc-url $RPC_URL
```

Do not use `getDeposit()` on `CompanyPaymaster`; the standalone implementation does not expose that function.

### Deposit ETH into the EntryPoint

Call the paymaster's deposit function:

```bash
cast send $PAYMASTER_ADDRESS \
  "depositToEntryPoint()" \
  --value 0.1ether \
  --rpc-url $RPC_URL \
  --private-key $OWNER_KEY
```

The function forwards ETH into the EntryPoint deposit for the paymaster.

### Withdraw from the EntryPoint Deposit

Only the paymaster owner can withdraw its EntryPoint deposit:

```bash
cast send $PAYMASTER_ADDRESS \
  "withdrawFromEntryPoint(address,uint256)" \
  $RECIPIENT \
  $AMOUNT_WEI \
  --rpc-url $RPC_URL \
  --private-key $OWNER_KEY
```

### Withdraw Direct Contract Balance

ETH held directly by the paymaster contract can be withdrawn separately:

```bash
cast send $PAYMASTER_ADDRESS \
  "withdrawContractBalance(address,uint256)" \
  $RECIPIENT \
  $AMOUNT_WEI \
  --rpc-url $RPC_URL \
  --private-key $OWNER_KEY
```

These are separate operations. Withdrawing from the EntryPoint deposit does not withdraw ETH held directly by the paymaster contract.

---

## Interacting with the Contracts

### Signing UserOperations

Each shareholder signs the same UserOperation hash.

The account expects EIP-191 personal-sign signatures.

For example, using `viem`:

```typescript
const signature = await walletClient.signMessage({
  account: shareholderAddress,
  message: {
    raw: userOpHash,
  },
});
```

The recovered signer address is used to determine the shareholder's voting weight.

A valid signature alone is not sufficient: the combined share ownership must exceed 50%.

### Encoding Shareholder Signatures

The account expects an ABI-encoded `bytes[]` array.

Using `viem`:

```typescript
import {
  encodeAbiParameters,
  parseAbiParameters,
} from "viem";

const signatures = [
  aliceSignature,
  bobSignature,
];

const encodedSignatures = encodeAbiParameters(
  parseAbiParameters("bytes[]"),
  [signatures]
);
```

Assign the encoded signatures to the UserOperation:

```typescript
userOp.signature = encodedSignatures;
```

Only include signatures from shareholders who are approving the same UserOperation hash.

### Encoding paymasterAndData

This project uses ERC-4337 v0.7 packed UserOperations.

For v0.7, `paymasterAndData` contains:

| Field | Size |
|---|---:|
| Paymaster address | 20 bytes |
| Paymaster verification gas limit | 16 bytes |
| Paymaster post-operation gas limit | 16 bytes |
| **Total** | **52 bytes** |

Using `viem`:

```typescript
import { encodePacked } from "viem";

const paymasterAndData = encodePacked(
  ["address", "uint128", "uint128"],
  [
    PAYMASTER_ADDRESS,
    2_000_000n,
    2_000_000n,
  ]
);
```

The two gas-limit values should be adjusted according to the actual operation and bundler requirements.

Then construct the UserOperation:

```typescript
const userOp = {
  sender: COMPANY_ACCOUNT_ADDRESS,
  nonce,
  callData,
  signature: encodedSignatures,
  paymasterAndData,
  // Include the remaining v0.7 packed UserOperation fields.
};
```

Submit it through an ERC-4337-compatible bundler client.

The paymaster checks the operation sender against its configured company account. It does not perform an additional off-chain sponsorship signature check.

---

## Security Considerations

| Risk | Description and mitigation |
|---|---|
| Shareholder key compromise | A compromised shareholder key can authorize operations using that shareholder's registered voting weight. Protect shareholder signing keys. |
| Immutable shareholder configuration | Shareholders and share allocations cannot be changed after deployment. Re-deployment is required to change the configuration. |
| Majority threshold | The account requires strictly more than 50% of total shares. Verify the share allocation before deployment. |
| Duplicate signatures | Duplicate signers must not increase voting weight. The account rejects repeated signers. |
| Non-shareholder signatures | Addresses without registered shares must not be counted toward approval. |
| Paymaster deposit exhaustion | A depleted EntryPoint deposit prevents the paymaster from sponsoring further operations. Monitor and replenish it. |
| Paymaster owner compromise | The owner controls paymaster deposit withdrawals and contract-balance withdrawals. Protect the owner key. |
| Unlimited sponsorship exposure | The paymaster accepts operations from its configured account. The account's authorization system is therefore critical to limiting misuse. |
| EntryPoint trust | The account and paymaster rely on the configured EntryPoint. Use the intended, verified EntryPoint deployment. |
| Integer division | `totalShares / 2` uses integer division. For 101 total shares, at least 51 shares are required. |
| Direct ETH balance vs. deposit | ETH held by the paymaster contract is not the same as its EntryPoint deposit. Manage both separately. |
| Execution failures | A target contract may revert even after account authorization succeeds. Test target interactions and failure handling. |

**This project should undergo an independent security review before handling production funds.**

---

## Known Limitations

| Limitation | Implication |
|---|---|
| Immutable shareholders | Shareholder changes require deploying a new account. |
| Immutable share allocations | Voting weights cannot be adjusted after deployment. |
| Single configured company account | The paymaster sponsors only its configured account. |
| Single-call execution | The account exposes `execute`; it does not provide a dedicated `executeBatch` function. |
| Signature processing cost | More shareholder signatures increase validation gas consumption. |
| No paymaster post-operation accounting | The paymaster does not implement additional post-operation accounting or reimbursement logic. |
| ETH sponsorship dependency | Sponsored operations require sufficient EntryPoint deposit balance. |
| No automatic shareholder rotation | Lost or compromised shareholder keys require a new account deployment under the current design. |

---

## License

This project is licensed under the MIT License.


---

**Built with Solidity, Foundry, and ERC-4337.**