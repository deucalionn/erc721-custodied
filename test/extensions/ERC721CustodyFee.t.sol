// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/IERC6093.sol";
import {ERC721CustodyFee} from "../../src/extensions/ERC721CustodyFee.sol";
import {IERC721CustodyFee} from "../../src/extensions/IERC721CustodyFee.sol";

contract MockERC20 is ERC20 {
    constructor(string memory n, string memory s) ERC20(n, s) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev Example collection using Core + CustodyFee extension (e.g. vaulted wine).
contract WineCollection is ERC721CustodyFee {
    constructor(
        string memory name_,
        string memory symbol_,
        address custodian_,
        uint64 periodDuration_,
        uint64 claimTimeout_,
        bool burnOnFulfill_
    ) ERC721CustodyFee(name_, symbol_, custodian_, periodDuration_, claimTimeout_, burnOnFulfill_) {}

    function mint(address to, uint256 tokenId, bytes32 commitment, uint256 initialPeriods) external onlyOwner {
        _mintCustodiedWithFee(to, tokenId, commitment, initialPeriods);
    }
}

contract ERC721CustodyFeeTest is Test {
    MockERC20 usdc;
    MockERC20 dai;
    WineCollection asset;

    address custodian = makeAddr("custodian");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    uint64 constant PERIOD = 30 days;
    uint64 constant TIMEOUT = 14 days;

    function setUp() public {
        usdc = new MockERC20("USDC", "USDC");
        dai = new MockERC20("DAI", "DAI");
        asset = new WineCollection("Chateau Margaux", "MARG", custodian, PERIOD, TIMEOUT, true);

        vm.startPrank(custodian);
        asset.setPaymentToken(address(usdc), 10e6);
        asset.setPaymentToken(address(dai), 10e18);
        asset.mint(alice, 1, keccak256("MARGAUX-2015-CASE-42"), 1);
        vm.stopPrank();

        usdc.mint(alice, 100e6);
        dai.mint(alice, 100e18);
        vm.startPrank(alice);
        usdc.approve(address(asset), type(uint256).max);
        dai.approve(address(asset), type(uint256).max);
        vm.stopPrank();
    }

    function test_SupportsCustodyFeeInterface() public view {
        assertEq(type(IERC721CustodyFee).interfaceId, bytes4(0x9c736799));
        assertTrue(asset.supportsInterface(0x9c736799)); // IERC721CustodyFee
        assertTrue(asset.supportsInterface(0x2d8d6eb0)); // IERC721Custodied
    }

    function test_MultiToken_CustodyOverdue_BlocksTransferAndClaim_WithoutViolatingERC5192() public {
        vm.warp(block.timestamp + PERIOD + 1);

        // Overdue is signaled via isCustodyOverdue(), keeping ERC-5192 locked() strictly event-driven
        assertTrue(asset.isCustodyOverdue(1));
        assertFalse(asset.locked(1));
        assertEq(asset.custodyFeeDue(1, address(dai)), 10e18);

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(ERC721CustodyFee.CustodyFeeOverdue.selector, 1));
        asset.transferFrom(alice, bob, 1);

        vm.expectRevert(abi.encodeWithSelector(ERC721CustodyFee.CustodyFeeOverdue.selector, 1));
        asset.requestClaim(1, keccak256("order-42"));

        asset.payCustodyFee(1, address(dai), 0);
        assertFalse(asset.isCustodyOverdue(1));
        asset.transferFrom(alice, bob, 1);
        vm.stopPrank();

        assertEq(asset.ownerOf(1), bob);
        assertEq(dai.balanceOf(custodian), 10e18);
    }

    function test_ExactPeriodMultiple_StrictlyAdvancesPaidUntil() public {
        // Warp to exactly 2 full periods past initial paidUntil
        vm.warp(uint256(asset.paidUntil(1)) + PERIOD);
        assertTrue(asset.isCustodyOverdue(1));

        vm.prank(alice);
        asset.payCustodyFee(1, address(usdc), 0);

        // Must strictly exceed block.timestamp so it doesn't re-expire 1 second later
        assertGt(asset.paidUntil(1), uint64(block.timestamp));
        assertFalse(asset.isCustodyOverdue(1));
    }

    function test_PrepayExtraPeriods_NonexistentToken_AndCannotDisableLastToken() public {
        uint64 initialPaidUntil = asset.paidUntil(1);

        vm.prank(alice);
        asset.payCustodyFee(1, address(usdc), 2);
        assertEq(asset.paidUntil(1), initialPaidUntil + 2 * PERIOD);

        // Non-existent token reverts on getters
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        asset.custodyFeeDue(999, address(usdc));

        // Custodian can disable one token, but cannot disable the last active payment token
        vm.startPrank(custodian);
        asset.setPaymentToken(address(dai), 0);
        vm.expectRevert(ERC721CustodyFee.CannotDisableLastPaymentToken.selector);
        asset.setPaymentToken(address(usdc), 0);
        vm.stopPrank();
    }
}
