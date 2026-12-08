// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {BaseAccount} from "account-abstraction/core/BaseAccount.sol";
import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";
import {PackedUserOperation} from "account-abstraction/interfaces/PackedUserOperation.sol";
import {SIG_VALIDATION_SUCCESS, SIG_VALIDATION_FAILED} from "account-abstraction/core/Helpers.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/// @title CompanyAccount
/// @author Abinash Paudel
/// @notice An ERC-4337 smart account that requires majority shareholder approval to execute transactions.
/// @dev Inherits from EIP-4337's BaseAccount. Validation logic enforces that signers collectively
///      hold more than 50% of total shares. Signatures are supplied as an ABI-encoded `bytes[]`
///      array inside `PackedUserOperation.signature`.
///
///      Security assumptions:
///      - The EntryPoint contract is trusted; only it may call `validateUserOp` and `execute`.
///      - Shareholder addresses and share weights are immutable after deployment.
///      - Duplicate signers within a single UserOp are rejected.
contract CompanyAccount is BaseAccount {
    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    /// @notice Maps a shareholder address to their share weight.
    /// @dev A value of 0 means the address is not a shareholder.
    mapping(address => uint256) public shares;

    /// @notice The sum of all shareholder share weights.
    /// @dev Used as the denominator when computing the approval threshold (> 50%).
    uint256 public totalShares;

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    /// @notice Thrown when a caller other than the EntryPoint invokes a restricted function.
    error NotEntryPoint();

    // -------------------------------------------------------------------------
    // Immutables
    // -------------------------------------------------------------------------

    /// @dev The canonical ERC-4337 EntryPoint this account is bound to.
    IEntryPoint private immutable _entryPoint;

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    /// @notice Deploys the CompanyAccount and registers shareholders with their share weights.
    /// @dev Reverts if:
    ///      - `shareholders` and `shareholdersShare` have different lengths.
    ///      - Any shareholder address is the zero address.
    ///      - A shareholder address appears more than once (duplicate detection via `shares` map).
    /// @param entrypoint Address of the ERC-4337 EntryPoint contract.
    /// @param shareholders Ordered array of shareholder addresses.
    /// @param shareholdersShare Ordered array of share weights corresponding to each shareholder.
    constructor(address entrypoint, address[] memory shareholders, uint256[] memory shareholdersShare) {
        require(shareholders.length == shareholdersShare.length, "Length mismatch");

        _entryPoint = IEntryPoint(entrypoint);

        for (uint256 i; i < shareholders.length; i++) {
            require(shareholders[i] != address(0), "Zero address");
            require(shares[shareholders[i]] == 0, "Duplicate");
            shares[shareholders[i]] = shareholdersShare[i];
            totalShares += shareholdersShare[i];
        }
    }

    // -------------------------------------------------------------------------
    // External / Public
    // -------------------------------------------------------------------------

    /// @inheritdoc BaseAccount
    /// @notice Returns the ERC-4337 EntryPoint this account delegates nonce and deposit management to.
    function entryPoint() public view override returns (IEntryPoint) {
        return _entryPoint;
    }

    /// @notice Validates a UserOperation submitted through the EntryPoint.
    /// @dev Overrides BaseAccount's stub. Only callable by the EntryPoint.
    ///      Delegates to `_validateSignature`; misses the nonce/prefund handling
    ///      that BaseAccount's default `validateUserOp` provides — extend if needed.
    /// @param userOp   The packed user operation to validate.
    /// @param userOpHash Keccak256 hash of the user operation (computed by the EntryPoint).
    /// @return validationData `SIG_VALIDATION_SUCCESS` (0) on success, `SIG_VALIDATION_FAILED` (1) on failure.
    function validateUserOp(PackedUserOperation calldata userOp, bytes32 userOpHash, uint256 missingAccountFunds)
        external
        override
        returns (uint256 validationData)
    {
        _requireEntryPoint();

        validationData = _validateSignature(userOp, userOpHash);

        _payPrefund(missingAccountFunds);
    }

    /// @notice Executes a call on behalf of the account.
    /// @dev Only callable by the EntryPoint. Bubbles up revert data from the target
    ///      using inline assembly for gas efficiency.
    /// @param target The address of the contract or EOA to call.
    /// @param value  The amount of ETH (in wei) to forward with the call.
    /// @param data   ABI-encoded calldata to send to `target`.
    function execute(address target, uint256 value, bytes calldata data) external {
        _requireEntryPoint();

        (bool success, bytes memory result) = target.call{value: value}(data);

        if (!success) {
            assembly {
                revert(add(result, 32), mload(result))
            }
        }
    }

    /// @notice Allows the account to receive ETH (e.g. for EntryPoint deposits).
    receive() external payable {}

    /// @dev Reverts with `NotEntryPoint` if the caller is not the registered EntryPoint.
    function _requireEntryPoint() internal view {
        if (msg.sender != address(_entryPoint)) {
            revert NotEntryPoint();
        }
    }

    /// @notice Validates that the aggregated signers hold strictly more than 50% of total shares.
    /// @dev Signature encoding: `abi.encode(bytes[] memory signatures)` where each element is
    ///      a standard 65-byte ECDSA signature over the EIP-191 personal-sign digest of `userOpHash`.
    ///
    ///      Validation rules (any violation returns `SIG_VALIDATION_FAILED`):
    ///      1. At least one signature must be present.
    ///      2. No duplicate signers within the same UserOp.
    ///      3. Every recovered signer must be a registered shareholder (`shares[signer] > 0`).
    ///      4. The sum of recovered signers' shares must be > `totalShares / 2`.
    ///
    /// @param userOp     The packed user operation containing the encoded signature bundle.
    /// @param userOpHash The EntryPoint-computed hash of the user operation.
    /// @return `SIG_VALIDATION_SUCCESS` if threshold is met, `SIG_VALIDATION_FAILED` otherwise.
    function _validateSignature(PackedUserOperation calldata userOp, bytes32 userOpHash)
        internal
        view
        override
        returns (uint256)
    {
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(userOpHash);

        bytes[] memory signatures = abi.decode(userOp.signature, (bytes[]));

        if (signatures.length == 0) {
            return SIG_VALIDATION_FAILED;
        }

        address[] memory recoveredSigners = new address[](signatures.length);
        uint256 approvedShares;

        for (uint256 i; i < signatures.length; i++) {
            address signer = ECDSA.recover(digest, signatures[i]);

            // Reject duplicate signers (O(n²) — acceptable for small shareholder sets)
            for (uint256 j; j < i; j++) {
                if (recoveredSigners[j] == signer) {
                    return SIG_VALIDATION_FAILED;
                }
            }

            recoveredSigners[i] = signer;

            uint256 signerShares = shares[signer];
            if (signerShares == 0) {
                return SIG_VALIDATION_FAILED;
            }

            approvedShares += signerShares;
        }

        return approvedShares > totalShares / 2 ? SIG_VALIDATION_SUCCESS : SIG_VALIDATION_FAILED;
    }
}
