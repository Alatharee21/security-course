// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import {UACatsDivision} from "src/UACatsDivision.sol";

contract OverpaymentPoCTest is Test {
    UACatsDivision nft;
    address owner = makeAddr("owner");
    address user  = makeAddr("user");

    function setUp() public {
        vm.prank(owner);
        nft = new UACatsDivision("https://meta/", "https://cmeta/");
        vm.prank(owner);
        nft.activateSales(true);
        vm.deal(user, 10 ether);
    }

    // PROOF: overpayment is silently kept by the contract.
    function test_OverpaymentIsKept() public {
        uint price = nft.PRICE();                 // 0.065 ether
        uint overpay = 0.1 ether;                 // user sends MORE than price

        uint userBefore  = user.balance;
        uint contBefore  = address(nft).balance;

        vm.prank(user);
        nft.mintNFTs{value: overpay}(1);

        // User paid the FULL 0.1 ETH...
        assertEq(user.balance, userBefore - overpay);
        // ...received exactly 1 token...
        assertEq(nft.balanceOf(user), 1);
        // ...and got NO refund: contract kept everything.
        assertEq(address(nft).balance, contBefore + overpay);
        assertGt(address(nft).balance - contBefore, price, "excess kept by contract");
    }

    // PROOF: the owner's withdraw() sweeps the user's overpayment too.
    function test_OwnerWithdrawSweepsOverpayment() public {
        vm.prank(user);
        nft.mintNFTs{value: 0.1 ether}(1);        // 0.035 ETH excess

        uint ownerBefore = owner.balance;
        vm.prank(owner);
        nft.withdraw();

        // Owner receives the whole balance, including the user's 0.035 ETH excess.
        assertEq(owner.balance - ownerBefore, 0.1 ether);
        assertEq(address(nft).balance, 0);
    }

    // Sanity: exact payment behaves normally (no regression).
    function test_ExactPayment() public {
        uint userBefore = user.balance;
        vm.prank(user);
        nft.mintNFTs{value: nft.PRICE()}(1);
        assertEq(user.balance, userBefore - nft.PRICE());
        assertEq(nft.balanceOf(user), 1);
    }
}
