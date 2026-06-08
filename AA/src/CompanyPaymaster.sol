// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";
import {PackedUserOperation} from "account-abstraction/interfaces/PackedUserOperation.sol";

/// @title CompanyPaymaster
/// @author Abinash Paudel
/// @notice An ERC-4337 paymaster that sponsors gas exclusively for the `CompanyAccount` without external base contracts.
contract CompanyPaymaster {
    IEntryPoint public immutable entryPoint;
    address public immutable companyAccount;
    address public owner;

    // Custom errors for gas efficiency
    error OnlyEntryPoint();
    error OnlyOwner();
    error NotCompanyAccount();
    error FailedToSendETH();

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    constructor(
        IEntryPoint _entryPoint,
        address _owner,
        address _companyAccount
    ) {
        entryPoint = _entryPoint;
        owner = _owner;
        companyAccount = _companyAccount;
        emit OwnershipTransferred(address(0), _owner);
    }

    /// @notice Validates a paymaster user operation.
    /// @dev Called by the EntryPoint during the verification loop.
    /// @param userOp The packed user operation structure.
    /// @return context The context to pass to postOp (empty here).
    /// @return validationResult Packed validation data (0 indicates success).
    function validatePaymasterUserOp(
        PackedUserOperation calldata userOp,
        bytes32, /* userOpHash */
        uint256 /* maxCost */
    ) external view returns (bytes memory context, uint256 validationResult) {
        // 1. Enforce that only the EntryPoint can call this function
        if (msg.sender != address(entryPoint)) revert OnlyEntryPoint();

        // 2. Enforce the exclusive whitelist constraint
        if (userOp.sender != companyAccount) revert NotCompanyAccount();

        // 3. Return (0, 0) indicating signature is valid (no signature used here) 
        // and has no time-bound restrictions.
        return ("", 0);
    }

    /// @notice ERC-4337 v0.7 post-operation hook.
    /// @dev This function must exist if the EntryPoint expects it, but since we return an 
    /// empty context in validation, the EntryPoint will not trigger this. We include it 
    /// for full interface completeness if required.
    function postOp(
        uint256 mode,
        bytes calldata context,
        uint256 actualGasCost,
        uint256 actualUserOpFeePerGas
    ) external pure {}

    /// @notice Deposit ETH directly into the EntryPoint for this paymaster's balance.
    function depositToEntryPoint() external payable {
        entryPoint.depositTo{value: msg.value}(address(this));
    }

    /// @notice Withdraw ETH from the paymaster's balance inside the EntryPoint.
    /// @param withdrawAddress The target address to receive the funds.
    /// @param amount The amount of native tokens to withdraw.
    function withdrawFromEntryPoint(address payable withdrawAddress, uint256 amount) external onlyOwner {
        entryPoint.withdrawTo(withdrawAddress, amount);
    }

    /// @notice Withdraws ETH held directly in this contract instance (if any).
    function withdrawContractBalance(address payable withdrawAddress, uint256 amount) external onlyOwner {
        (bool success, ) = withdrawAddress.call{value: amount}("");
        if (!success) revert FailedToSendETH();
    }

    /// @notice Allows transferring control of the paymaster management.
    function transferOwnership(address newOwner) external onlyOwner {
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    /// @notice Add stake to EntryPoint to comply with reputation and bundling requirements.
    function addStake(uint32 unstakeDelaySec) external payable onlyOwner {
        entryPoint.addStake{value: msg.value}(unstakeDelaySec);
    }

    /// @notice Unlock stake from EntryPoint.
    function unlockStake() external onlyOwner {
        entryPoint.unlockStake();
    }

    /// @notice Withdraw unlocked stake from EntryPoint.
    function withdrawStake(address payable withdrawAddress) external onlyOwner {
        entryPoint.withdrawStake(withdrawAddress);
    }

    receive() external payable {}
}