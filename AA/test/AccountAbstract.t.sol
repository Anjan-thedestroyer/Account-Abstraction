// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EntryPoint} from "account-abstraction/core/EntryPoint.sol";
import {PackedUserOperation} from "account-abstraction/interfaces/PackedUserOperation.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {
    SIG_VALIDATION_SUCCESS,
    SIG_VALIDATION_FAILED
} from "account-abstraction/core/Helpers.sol";
import {Test} from "forge-std/Test.sol";
import {CompanyAccount} from "../src/CompanyAccount.sol";
import {CompanyPaymaster} from "../src/CompanyPaymaster.sol";

contract CompanyAccountTest is Test {
    CompanyAccount account;
    CompanyPaymaster paymaster;
    EntryPoint entrypoint;
    TargetContract public target;

    // Private keys
    uint256 shareHolder1Pk = 0x1111;
    uint256 shareHolder2Pk = 0x2222;
    uint256 shareHolder3Pk = 0x3333;
    uint256 nonShareholderPk = 0x9999;

    // Addresses
    address shareHolder1;
    address shareHolder2;
    address shareHolder3;
    address nonShareholder;

    function setUp() public {
        shareHolder1 = vm.addr(shareHolder1Pk);
        shareHolder2 = vm.addr(shareHolder2Pk);
        shareHolder3 = vm.addr(shareHolder3Pk);
        nonShareholder = vm.addr(nonShareholderPk);

        address[] memory shareholders = new address[](3);
        uint256[] memory shares = new uint256[](3);

        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder2;
        shareholders[2] = shareHolder3;

        // Total Shares = 255 + 355 + 955 = 1565. Majority (>= 50%) = 783 shares.
        shares[0] = 255;
        shares[1] = 355;
        shares[2] = 955;

        entrypoint = new EntryPoint();

        account = new CompanyAccount(
            address(entrypoint),
            shareholders,
            shares
        );

        paymaster = new CompanyPaymaster(
            entrypoint,
            address(this),
            address(account)
        );

        // Fund accounts and Paymaster
        entrypoint.depositTo{value: 10 ether}(address(paymaster));
        vm.deal(address(account), 5 ether);
        target = new TargetContract();
    }

    // --- Helper Functions ---

    function _createBaseUserOp(uint256 nonce) internal view returns (PackedUserOperation memory) {
        bytes memory callData = abi.encodeWithSelector(
            CompanyAccount.execute.selector,
            address(target),
            0,
            abi.encodeWithSelector(TargetContract.setCount.selector, 42)
        );

        return PackedUserOperation({
            sender: address(account),
            nonce: nonce,
            initCode: "",
            callData: callData,
            accountGasLimits: bytes32(abi.encodePacked(uint128(2_000_000), uint128(2_000_000))),
            preVerificationGas: 50_000,
            gasFees: bytes32(abi.encodePacked(uint128(1 gwei), uint128(1 gwei))),
            paymasterAndData: abi.encodePacked(address(paymaster)),
            signature: ""
        });
    }

    function _signUserOp(PackedUserOperation memory userOp, uint256[] memory privateKeys) internal view returns (bytes memory) {
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(userOpHash);

        bytes[] memory signatures = new bytes[](privateKeys.length);
        for (uint256 i = 0; i < privateKeys.length; i++) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKeys[i], digest);
            signatures[i] = abi.encodePacked(r, s, v);
        }
        return abi.encode(signatures);
    }

    // --- Deployment & Initialization Tests ---

    function test_Constructor_InitializesCorrectly() view public {
        assertEq(account.shares(shareHolder1), 255);
        assertEq(account.shares(shareHolder2), 355);
        assertEq(account.shares(shareHolder3), 955);
        assertEq(account.totalShares(), 1565);
        assertEq(address(account.entryPoint()), address(entrypoint));
    }

    function test_Constructor_RevertOnLengthMismatch() public {
        address[] memory shareholders = new address[](2);
        uint256[] memory shares = new uint256[](1);
        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder2;
        shares[0] = 255;

        vm.expectRevert("Length mismatch");
        new CompanyAccount(address(entrypoint), shareholders, shares);
    }

    function test_Constructor_RevertOnZeroAddressShareholder() public {
        address[] memory shareholders = new address[](1);
        uint256[] memory shares = new uint256[](1);
        shareholders[0] = address(0);
        shares[0] = 255;

        vm.expectRevert("Zero address");
        new CompanyAccount(address(entrypoint), shareholders, shares);
    }

    function test_Constructor_RevertOnDuplicateShareholder() public {
        address[] memory shareholders = new address[](2);
        uint256[] memory shares = new uint256[](2);
        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder1;
        shares[0] = 255;
        shares[1] = 355;

        vm.expectRevert("Duplicate");
        new CompanyAccount(address(entrypoint), shareholders, shares);
    }

    // --- Direct Call Boundaries (Security Rules) ---

    function test_ValidateUserOp_RevertIfNotEntryPoint() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(0xdeadbeef));
        vm.expectRevert(CompanyAccount.NotEntryPoint.selector);
        account.validateUserOp(userOp, userOpHash, 0);
    }

    function test_Execute_RevertIfNotEntryPoint() public {
        vm.prank(address(0xdeadbeef));
        vm.expectRevert(CompanyAccount.NotEntryPoint.selector);
        account.execute(address(target), 0, abi.encodeWithSelector(TargetContract.setCount.selector, 42));
    }

    // --- Validation Logic & Multi-Sig Weight Tests ---

    function test_ValidateUserOp_SuccessWithAbsoluteMajority() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);
        uint256[] memory signers = new uint256[](1);
        signers[0] = shareHolder3Pk; // 955 shares > (1565 / 2)

        userOp.signature = _signUserOp(userOp, signers);
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(entrypoint));
        uint256 validationData = account.validateUserOp(userOp, userOpHash, 0);
        assertEq(validationData, SIG_VALIDATION_SUCCESS);
    }

    function test_ValidateUserOp_SuccessWithCombinedMajority() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);
        uint256[] memory signers = new uint256[](2);
        signers[0] = shareHolder1Pk; // 255
        signers[1] = shareHolder2Pk; // 355 -> Total: 610 (Not majority yet)

        userOp.signature = _signUserOp(userOp, signers);
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(entrypoint));
        uint256 validationData = account.validateUserOp(userOp, userOpHash, 0);
        assertEq(validationData, SIG_VALIDATION_FAILED);

        // Add shareholder 1 + 3 combined
        uint256[] memory signers2 = new uint256[](2);
        signers2[0] = shareHolder1Pk;
        signers2[1] = shareHolder3Pk; // 255 + 955 = 1210 -> Majority

        userOp.signature = _signUserOp(userOp, signers2);
        userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(entrypoint));
        validationData = account.validateUserOp(userOp, userOpHash, 0);
        assertEq(validationData, SIG_VALIDATION_SUCCESS);
    }

    function test_ValidateUserOp_FailIfNoSignatures() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);
        userOp.signature = abi.encode(new bytes[](0)); // Explicitly empty decoded array
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(entrypoint));
        uint256 validationData = account.validateUserOp(userOp, userOpHash, 0);
        assertEq(validationData, SIG_VALIDATION_FAILED);
    }

    function test_ValidateUserOp_FailIfSignatureDuplicated() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);
        uint256[] memory signers = new uint256[](2);
        signers[0] = shareHolder3Pk; 
        signers[1] = shareHolder3Pk; // Maliciously duplicating high weight signer signature

        userOp.signature = _signUserOp(userOp, signers);
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(entrypoint));
        uint256 validationData = account.validateUserOp(userOp, userOpHash, 0);
        assertEq(validationData, SIG_VALIDATION_FAILED);
    }

    function test_ValidateUserOp_FailIfNonShareholderSigns() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);
        uint256[] memory signers = new uint256[](2);
        signers[0] = shareHolder1Pk;
        signers[1] = nonShareholderPk; // Valid signature, but address holds 0 shares

        userOp.signature = _signUserOp(userOp, signers);
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(entrypoint));
        uint256 validationData = account.validateUserOp(userOp, userOpHash, 0);
        assertEq(validationData, SIG_VALIDATION_FAILED);
    }

    function test_E2E_ExecutionRevertsIfTargetFails() public {
        // Encode a payload that triggers a revert in the target contract
        bytes memory failingCallData = abi.encodeWithSelector(
            CompanyAccount.execute.selector,
            address(target),
            0,
            abi.encodeWithSelector(TargetContract.revertingAction.selector)
        );

        PackedUserOperation memory userOp = _createBaseUserOp(0);
        userOp.callData = failingCallData;

        uint256[] memory signers = new uint256[](1);
        signers[0] = shareHolder3Pk;
        userOp.signature = _signUserOp(userOp, signers);

        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = userOp;

        // EntryPoint will pass validation, but execution phase should revert inner transaction
        // handleOps throws FailedOp error if execution fails during direct processing without a wallet factory catch
        vm.expectRevert();
        entrypoint.handleOps(ops, payable(address(this)));
    }

    function test_Receive_AcceptsNativeCurrency() public {
        uint256 initialBalance = address(account).balance;
        
        (bool success, ) = address(account).call{value: 1 ether}("");
        assertTrue(success);
        assertEq(address(account).balance, initialBalance + 1 ether);
    }
}

contract TargetContract {
    uint256 public count;
    error TargetExecutionError();

    function setCount(uint256 _count) external {
        count = _count;
    }

    function revertingAction() external pure {
        revert TargetExecutionError();
    }
}