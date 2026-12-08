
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
    CompanyAccount internal account;
    CompanyPaymaster internal paymaster;
    EntryPoint internal entrypoint;
    TargetContract internal target;

    uint256 internal shareHolder1Pk = 0x1111;
    uint256 internal shareHolder2Pk = 0x2222;
    uint256 internal shareHolder3Pk = 0x3333;
    uint256 internal nonShareholderPk = 0x9999;

    address internal shareHolder1;
    address internal shareHolder2;
    address internal shareHolder3;
    address internal nonShareholder;

    address internal constant BENEFICIARY = address(0xBEEF);

    function setUp() public {
        vm.deal(address(this), 100 ether);

        shareHolder1 = vm.addr(shareHolder1Pk);
        shareHolder2 = vm.addr(shareHolder2Pk);
        shareHolder3 = vm.addr(shareHolder3Pk);
        nonShareholder = vm.addr(nonShareholderPk);

        address[] memory shareholders = new address[](3);
        uint256[] memory shares_ = new uint256[](3);

        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder2;
        shareholders[2] = shareHolder3;

        // Total = 1,565. A strict majority is at least 783 shares.
        shares_[0] = 255;
        shares_[1] = 355;
        shares_[2] = 955;

        entrypoint = new EntryPoint();

        account = new CompanyAccount(
            address(entrypoint),
            shareholders,
            shares_
        );

        paymaster = new CompanyPaymaster(
            entrypoint,
            address(this),
            address(account)
        );

        // Fund the paymaster through its public deposit function.
        paymaster.depositToEntryPoint{value: 10 ether}();

        // Fund the account for unsponsored UserOperations.
        vm.deal(address(account), 5 ether);

        target = new TargetContract();
    }

    // -------------------------------------------------------------------------
    // UserOperation helpers
    // -------------------------------------------------------------------------

    function _createUserOp(
        CompanyAccount account_,
        uint256 nonce,
        bool sponsored,
        bytes memory callData
    ) internal view returns (PackedUserOperation memory) {
        return PackedUserOperation({
            sender: address(account_),
            nonce: nonce,
            initCode: "",
            callData: callData,
            accountGasLimits: bytes32(
                abi.encodePacked(uint128(2_000_000), uint128(2_000_000))
            ),
            preVerificationGas: 50_000,
            gasFees: bytes32(
                abi.encodePacked(uint128(1 gwei), uint128(1 gwei))
            ),
            paymasterAndData: sponsored
                ? abi.encodePacked(
                    address(paymaster),
                    uint128(2_000_000),
                    uint128(2_000_000)
                )
                : bytes(""),
            signature: ""
        });
    }

    function _targetCallData(
        uint256 newCount
    ) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CompanyAccount.execute.selector,
            address(target),
            0,
            abi.encodeWithSelector(
                TargetContract.setCount.selector,
                newCount
            )
        );
    }

    function _createBaseUserOp(
        uint256 nonce
    ) internal view returns (PackedUserOperation memory) {
        return _createUserOp(
            account,
            nonce,
            true,
            _targetCallData(42)
        );
    }

    function _signUserOp(
        PackedUserOperation memory userOp,
        uint256[] memory privateKeys
    ) internal view returns (bytes memory) {
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(
            userOpHash
        );

        bytes[] memory signatures = new bytes[](privateKeys.length);

        for (uint256 i; i < privateKeys.length; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(
                privateKeys[i],
                digest
            );

            signatures[i] = abi.encodePacked(r, s, v);
        }

        return abi.encode(signatures);
    }

    function _validate(
        CompanyAccount account_,
        PackedUserOperation memory userOp,
        uint256 missingAccountFunds
    ) internal returns (uint256 validationData) {
        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(entrypoint));

        validationData = account_.validateUserOp(
            userOp,
            userOpHash,
            missingAccountFunds
        );
    }

    function _handleOne(
        PackedUserOperation memory userOp
    ) internal {
        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = userOp;

        entrypoint.handleOps(
            ops,
            payable(BENEFICIARY)
        );
    }

    // -------------------------------------------------------------------------
    // CompanyAccount constructor and configuration
    // -------------------------------------------------------------------------

    function test_Constructor_InitializesCorrectly() public view {
        assertEq(account.shares(shareHolder1), 255);
        assertEq(account.shares(shareHolder2), 355);
        assertEq(account.shares(shareHolder3), 955);

        assertEq(account.totalShares(), 1565);

        assertEq(
            address(account.entryPoint()),
            address(entrypoint)
        );
    }

    function test_Constructor_RevertOnLengthMismatch() public {
        address[] memory shareholders = new address[](2);
        uint256[] memory shares_ = new uint256[](1);

        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder2;
        shares_[0] = 255;

        vm.expectRevert(bytes("Length mismatch"));

        new CompanyAccount(
            address(entrypoint),
            shareholders,
            shares_
        );
    }

    function test_Constructor_RevertOnZeroAddressShareholder() public {
        address[] memory shareholders = new address[](1);
        uint256[] memory shares_ = new uint256[](1);

        shareholders[0] = address(0);
        shares_[0] = 255;

        vm.expectRevert(bytes("Zero address"));

        new CompanyAccount(
            address(entrypoint),
            shareholders,
            shares_
        );
    }

    function test_Constructor_RevertOnDuplicateShareholder() public {
        address[] memory shareholders = new address[](2);
        uint256[] memory shares_ = new uint256[](2);

        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder1;

        shares_[0] = 255;
        shares_[1] = 355;

        vm.expectRevert(bytes("Duplicate"));

        new CompanyAccount(
            address(entrypoint),
            shareholders,
            shares_
        );
    }

    // -------------------------------------------------------------------------
    // CompanyAccount access control
    // -------------------------------------------------------------------------

    function test_ValidateUserOp_RevertIfNotEntryPoint() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        bytes32 userOpHash = entrypoint.getUserOpHash(userOp);

        vm.prank(address(0xDEAD));

        vm.expectRevert(CompanyAccount.NotEntryPoint.selector);

        account.validateUserOp(
            userOp,
            userOpHash,
            0
        );
    }

    function test_Execute_RevertIfNotEntryPoint() public {
        vm.prank(address(0xDEAD));

        vm.expectRevert(CompanyAccount.NotEntryPoint.selector);

        account.execute(
            address(target),
            0,
            abi.encodeWithSelector(
                TargetContract.setCount.selector,
                42
            )
        );
    }

    // -------------------------------------------------------------------------
    // CompanyAccount signature validation
    // -------------------------------------------------------------------------

    function test_ValidateUserOp_SuccessWithAbsoluteMajority() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        uint256[] memory signers = new uint256[](1);
        signers[0] = shareHolder3Pk; // 955 > 782

        userOp.signature = _signUserOp(userOp, signers);

        assertEq(
            _validate(account, userOp, 0),
            SIG_VALIDATION_SUCCESS
        );
    }

    function test_ValidateUserOp_FailsWithoutMajorityAndPassesWithMajority()
        public
    {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        uint256[] memory insufficientSigners = new uint256[](2);

        insufficientSigners[0] = shareHolder1Pk;
        insufficientSigners[1] = shareHolder2Pk; // 610 <= 782

        userOp.signature = _signUserOp(
            userOp,
            insufficientSigners
        );

        assertEq(
            _validate(account, userOp, 0),
            SIG_VALIDATION_FAILED
        );

        uint256[] memory majoritySigners = new uint256[](2);

        majoritySigners[0] = shareHolder1Pk;
        majoritySigners[1] = shareHolder3Pk; // 1,210 > 782

        userOp.signature = _signUserOp(
            userOp,
            majoritySigners
        );

        assertEq(
            _validate(account, userOp, 0),
            SIG_VALIDATION_SUCCESS
        );
    }

    function test_ValidateUserOp_FailIfNoSignatures() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        userOp.signature = abi.encode(new bytes[](0));

        assertEq(
            _validate(account, userOp, 0),
            SIG_VALIDATION_FAILED
        );
    }

    function test_ValidateUserOp_FailIfSignatureDuplicated() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        uint256[] memory signers = new uint256[](2);

        signers[0] = shareHolder3Pk;
        signers[1] = shareHolder3Pk;

        userOp.signature = _signUserOp(userOp, signers);

        assertEq(
            _validate(account, userOp, 0),
            SIG_VALIDATION_FAILED
        );
    }

    function test_ValidateUserOp_FailIfNonShareholderSigns() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        uint256[] memory signers = new uint256[](2);

        signers[0] = shareHolder1Pk;
        signers[1] = nonShareholderPk;

        userOp.signature = _signUserOp(userOp, signers);

        assertEq(
            _validate(account, userOp, 0),
            SIG_VALIDATION_FAILED
        );
    }

    function test_ValidateUserOp_OddTotal101_RequiresAtLeast51Shares()
        public
    {
        address[] memory shareholders = new address[](2);
        uint256[] memory shares_ = new uint256[](2);

        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder2;

        shares_[0] = 50;
        shares_[1] = 51;

        CompanyAccount oddAccount = new CompanyAccount(
            address(entrypoint),
            shareholders,
            shares_
        );

        PackedUserOperation memory userOp = _createUserOp(
            oddAccount,
            0,
            false,
            _targetCallData(101)
        );

        uint256[] memory signer50 = new uint256[](1);
        signer50[0] = shareHolder1Pk;

        userOp.signature = _signUserOp(userOp, signer50);

        assertEq(
            _validate(oddAccount, userOp, 0),
            SIG_VALIDATION_FAILED
        );

        uint256[] memory signer51 = new uint256[](1);
        signer51[0] = shareHolder2Pk;

        userOp.signature = _signUserOp(userOp, signer51);

        assertEq(
            _validate(oddAccount, userOp, 0),
            SIG_VALIDATION_SUCCESS
        );
    }

    function testFuzz_ValidateUserOp_OddShareTotals(
        uint96 totalSeed,
        uint96 firstShareSeed
    ) public {
        uint256 total = uint256(totalSeed) | 1;

        vm.assume(total >= 3);

        uint256 firstShares = bound(
            firstShareSeed,
            1,
            total - 1
        );

        uint256 secondShares = total - firstShares;

        address[] memory shareholders = new address[](2);
        uint256[] memory shares_ = new uint256[](2);

        shareholders[0] = shareHolder1;
        shareholders[1] = shareHolder2;

        shares_[0] = firstShares;
        shares_[1] = secondShares;

        CompanyAccount fuzzAccount = new CompanyAccount(
            address(entrypoint),
            shareholders,
            shares_
        );

        PackedUserOperation memory userOp = _createUserOp(
            fuzzAccount,
            0,
            false,
            _targetCallData(777)
        );

        uint256[] memory signer = new uint256[](1);
        signer[0] = shareHolder1Pk;

        userOp.signature = _signUserOp(userOp, signer);

        uint256 actual = _validate(
            fuzzAccount,
            userOp,
            0
        );

        uint256 expected = firstShares > total / 2
            ? SIG_VALIDATION_SUCCESS
            : SIG_VALIDATION_FAILED;

        assertEq(actual, expected);
        assertEq(firstShares + secondShares, total);
    }

    // -------------------------------------------------------------------------
    // CompanyPaymaster validation and access control
    // -------------------------------------------------------------------------

    function test_Paymaster_RejectsCallsNotFromEntryPoint() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        vm.expectRevert(CompanyPaymaster.OnlyEntryPoint.selector);

        paymaster.validatePaymasterUserOp(
            userOp,
            bytes32(0),
            0
        );
    }

    function test_Paymaster_RejectsOtherSenders() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        userOp.sender = nonShareholder;

        vm.prank(address(entrypoint));

        vm.expectRevert(
            CompanyPaymaster.NotCompanyAccount.selector
        );

        paymaster.validatePaymasterUserOp(
            userOp,
            bytes32(0),
            0
        );
    }

    function test_Paymaster_AcceptsConfiguredCompanyAccount() public {
        PackedUserOperation memory userOp = _createBaseUserOp(0);

        vm.prank(address(entrypoint));

        (bytes memory context, uint256 validationData) =
            paymaster.validatePaymasterUserOp(
                userOp,
                bytes32(0),
                1 ether
            );

        assertEq(context.length, 0);
        assertEq(validationData, 0);
    }

    function test_Paymaster_DepositToEntryPoint() public {
        uint256 beforeDeposit = entrypoint.balanceOf(
            address(paymaster)
        );

        paymaster.depositToEntryPoint{value: 1 ether}();

        assertEq(
            entrypoint.balanceOf(address(paymaster)),
            beforeDeposit + 1 ether
        );
    }

    function test_Paymaster_OnlyOwnerCanWithdrawEntryPointDeposit()
        public
    {
        vm.prank(nonShareholder);

        vm.expectRevert(CompanyPaymaster.OnlyOwner.selector);

        paymaster.withdrawFromEntryPoint(
            payable(BENEFICIARY),
            1 ether
        );
    }

    function test_Paymaster_OwnerCanWithdrawEntryPointDeposit()
        public
    {
        uint256 beforeDeposit = entrypoint.balanceOf(
            address(paymaster)
        );

        uint256 beforeRecipient = BENEFICIARY.balance;

        paymaster.withdrawFromEntryPoint(
            payable(BENEFICIARY),
            1 ether
        );

        assertEq(
            entrypoint.balanceOf(address(paymaster)),
            beforeDeposit - 1 ether
        );

        assertEq(
            BENEFICIARY.balance,
            beforeRecipient + 1 ether
        );
    }

    function test_Paymaster_OnlyOwnerCanWithdrawDirectBalance()
        public
    {
        vm.deal(address(paymaster), 1 ether);

        vm.prank(nonShareholder);

        vm.expectRevert(CompanyPaymaster.OnlyOwner.selector);

        paymaster.withdrawContractBalance(
            payable(BENEFICIARY),
            1 ether
        );
    }

    function test_Paymaster_OwnerCanWithdrawDirectBalance()
        public
    {
        vm.deal(address(paymaster), 1 ether);

        uint256 beforeRecipient = BENEFICIARY.balance;

        paymaster.withdrawContractBalance(
            payable(BENEFICIARY),
            1 ether
        );

        assertEq(address(paymaster).balance, 0);

        assertEq(
            BENEFICIARY.balance,
            beforeRecipient + 1 ether
        );
    }

    function test_Paymaster_OwnerCanTransferOwnership() public {
        address newOwner = address(0xABCD);

        paymaster.transferOwnership(newOwner);

        assertEq(paymaster.owner(), newOwner);
    }

    function test_Paymaster_NonOwnerCannotTransferOwnership()
        public
    {
        vm.prank(nonShareholder);

        vm.expectRevert(CompanyPaymaster.OnlyOwner.selector);

        paymaster.transferOwnership(address(0xABCD));
    }

    // -------------------------------------------------------------------------
    // End-to-end EntryPoint execution
    // -------------------------------------------------------------------------

    function test_E2E_SponsoredHandleOpsExecutesTargetAndChargesPaymaster()
        public
    {
        uint256 depositBefore = entrypoint.balanceOf(
            address(paymaster)
        );

        PackedUserOperation memory userOp = _createBaseUserOp(0);

        uint256[] memory signers = new uint256[](1);
        signers[0] = shareHolder3Pk;

        userOp.signature = _signUserOp(userOp, signers);

        _handleOne(userOp);

        assertEq(
            target.count(),
            42,
            "target state was not updated"
        );

        assertLt(
            entrypoint.balanceOf(address(paymaster)),
            depositBefore,
            "paymaster deposit was not charged"
        );
    }

    function test_E2E_UnSponsoredHandleOpsUsesAccountPrefund()
        public
    {
        uint256 accountBalanceBefore = address(account).balance;

        PackedUserOperation memory userOp = _createUserOp(
            account,
            0,
            false,
            _targetCallData(99)
        );

        uint256[] memory signers = new uint256[](1);
        signers[0] = shareHolder3Pk;

        userOp.signature = _signUserOp(userOp, signers);

        _handleOne(userOp);

        assertEq(
            target.count(),
            99,
            "unsponsored operation did not execute"
        );

        assertLt(
            address(account).balance,
            accountBalanceBefore,
            "account did not transfer missing prefund"
        );
    }

    function test_E2E_ExecutionFailureDoesNotChangeTargetState()
        public
    {
        bytes memory failingCallData = abi.encodeWithSelector(
            CompanyAccount.execute.selector,
            address(target),
            0,
            abi.encodeWithSelector(
                TargetContract.revertingAction.selector
            )
        );

        PackedUserOperation memory userOp = _createUserOp(
            account,
            0,
            true,
            failingCallData
        );

        uint256[] memory signers = new uint256[](1);
        signers[0] = shareHolder3Pk;

        userOp.signature = _signUserOp(userOp, signers);

        _handleOne(userOp);

        assertEq(target.count(), 0);
    }

    // -------------------------------------------------------------------------
    // ETH receiving
    // -------------------------------------------------------------------------

    function test_Receive_AcceptsNativeCurrency() public {
        uint256 initialBalance = address(account).balance;

        (bool success, ) = address(account).call{value: 1 ether}("");

        assertTrue(success);

        assertEq(
            address(account).balance,
            initialBalance + 1 ether
        );
    }
}

contract TargetContract {
    uint256 public count;

    error TargetExecutionError();

    function setCount(uint256 newCount) external {
        count = newCount;
    }

    function revertingAction() external pure {
        revert TargetExecutionError();
    }
}
