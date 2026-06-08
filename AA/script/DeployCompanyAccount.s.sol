// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";

import {EntryPoint} from "account-abstraction/core/EntryPoint.sol";
import {IEntryPoint} from "account-abstraction/interfaces/IEntryPoint.sol";

import {CompanyAccount} from "../src/CompanyAccount.sol";
import {CompanyPaymaster} from "../src/CompanyPaymaster.sol";

contract Deploy is Script{

    address constant ENTRY_POINT =0x0576a174D229E3cFA37253523E645A78A0C91B57;

    function run() external {
        uint256 deployerPk = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPk);
        IEntryPoint entryPoint = IEntryPoint(ENTRY_POINT);

        address[] memory shareholders = new address[](1);
        uint256[] memory shares = new uint256[](1);

        shareholders[0] = 0xe8bBB255573f65112AbbfC01ecC35dc36713a13B;
        shares[0] = 100;

        CompanyAccount account = new CompanyAccount(
            address(entryPoint),
            shareholders,
            shares
        );

        CompanyPaymaster paymaster = new CompanyPaymaster(
            entryPoint,
            vm.addr(deployerPk),
            address(account)
        );

        vm.stopBroadcast();

        console.log("EntryPoint:", ENTRY_POINT);
        console.log("Account:", address(account));
        console.log("Paymaster:", address(paymaster));


    }
}