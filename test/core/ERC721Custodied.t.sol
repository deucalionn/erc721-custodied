// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/IERC6093.sol";
import {ERC721Custodied} from "../../src/core/ERC721Custodied.sol";
import {IERC721Custodied} from "../../src/core/IERC721Custodied.sol";

/// @dev Minimal concrete collection using Core only (no custody fees).
contract CustodiedCollection is ERC721Custodied {
    address public minter;

    constructor(
        string memory name_,
        string memory symbol_,
        address custodian_,
        uint64 claimTimeout_,
        bool burnOnFulfill_
    ) ERC721Custodied(name_, symbol_, custodian_, claimTimeout_, burnOnFulfill_) {}

    function setMinter(address minter_) external onlyOwner {
        minter = minter_;
    }

    function mint(address to, uint256 tokenId, bytes32 commitment) external {
        require(msg.sender == owner() || msg.sender == minter, "unauthorized");
        _mintCustodied(to, tokenId, commitment);
    }

    function mintAndClaim(address to, uint256 tokenId, bytes32 commitment, bytes32 claimDataHash) external {
        require(msg.sender == owner() || msg.sender == minter, "unauthorized");
        _mintAndClaimCustodied(to, tokenId, commitment, claimDataHash);
    }
}

contract ERC721CustodiedTest is Test {
    CustodiedCollection asset;

    address custodian = makeAddr("custodian");
    address saleContract = makeAddr("saleContract");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    uint64 constant TIMEOUT = 14 days;
    bytes32 constant SERIAL_HASH = keccak256("ROLEX-126500LN-0001");

    function setUp() public {
        asset = new CustodiedCollection("Vaulted Watch", "WATCH", custodian, TIMEOUT, true);

        vm.startPrank(custodian);
        asset.setMinter(saleContract);
        asset.mint(alice, 1, SERIAL_HASH);
        vm.stopPrank();
    }

    function test_SupportsInterfaces() public view {
        assertEq(type(IERC721Custodied).interfaceId, bytes4(0x2d8d6eb0));
        assertTrue(asset.supportsInterface(0x2d8d6eb0)); // IERC721Custodied
        assertTrue(asset.supportsInterface(0xb45a3c0e)); // IERC5192
    }

    function test_OptionalAssetCommitment_AndNonexistentTokenReverts() public {
        assertEq(asset.assetCommitment(1), SERIAL_HASH);

        // Mint without a specific physical commitment (bytes32(0) is allowed)
        vm.prank(custodian);
        asset.mint(alice, 3, bytes32(0));
        assertEq(asset.assetCommitment(3), bytes32(0));

        // Non-existent token must revert on locked() and redemptionState()
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        asset.locked(999);

        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        asset.redemptionState(999);
    }

    function test_HappyPath_ClaimInProgressFulfill_Burn() public {
        vm.startPrank(alice);
        asset.approve(bob, 1);
        assertEq(asset.getApproved(1), bob);

        // Zero claimDataHash must revert
        vm.expectRevert(ERC721Custodied.InvalidClaimData.selector);
        asset.requestClaim(1, bytes32(0));

        asset.requestClaim(1, keccak256("order-42"));
        vm.stopPrank();

        // Single-token approval is cleared and transfers are locked
        assertEq(asset.getApproved(1), address(0));
        assertTrue(asset.locked(1));

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ERC721Custodied.TokenLocked.selector, 1));
        asset.transferFrom(alice, bob, 1);

        vm.startPrank(custodian);
        asset.markInProgress(1, keccak256("REF-123"));
        asset.fulfillClaim(1, keccak256("signed-proof"));
        vm.stopPrank();

        assertEq(uint8(asset.redemptionState(1)), uint8(IERC721Custodied.RedemptionState.FULFILLED));
        vm.expectRevert();
        asset.ownerOf(1);
    }

    function test_MintAndClaim_BySaleContract() public {
        vm.prank(saleContract);
        asset.mintAndClaim(bob, 2, bytes32(0), keccak256("direct-claim"));

        assertEq(asset.ownerOf(2), bob);
        assertEq(uint8(asset.redemptionState(2)), uint8(IERC721Custodied.RedemptionState.CLAIM_REQUESTED));
        assertTrue(asset.locked(2));

        vm.prank(custodian);
        asset.fulfillClaim(2, keccak256("handover-proof"));
        vm.expectRevert();
        asset.ownerOf(2);
    }

    function test_FulfilledCertificate_StaysSoulboundWhenNotBurning() public {
        CustodiedCollection cert = new CustodiedCollection("Watch Cert", "WCERT", custodian, TIMEOUT, false);
        vm.prank(custodian);
        cert.mint(alice, 1, SERIAL_HASH);

        vm.prank(alice);
        cert.requestClaim(1, keccak256("order-99"));

        vm.prank(custodian);
        cert.fulfillClaim(1, keccak256("proof"));

        // Remains in holder wallet as a permanently locked (non-resellable) historical certificate
        assertEq(cert.ownerOf(1), alice);
        assertTrue(cert.locked(1));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ERC721Custodied.TokenLocked.selector, 1));
        cert.transferFrom(alice, bob, 1);
    }

    function test_HolderCanCancelAfterTimeout_AndOwnable2Step() public {
        vm.prank(alice);
        asset.requestClaim(1, keccak256("order-42"));

        vm.warp(block.timestamp + TIMEOUT);
        vm.prank(alice);
        asset.cancelClaim(1);

        assertEq(uint8(asset.redemptionState(1)), uint8(IERC721Custodied.RedemptionState.ACTIVE));
        assertFalse(asset.locked(1));

        // Ownable2Step requires explicit acceptance
        address newCustodian = makeAddr("newCustodian");
        vm.prank(custodian);
        asset.transferOwnership(newCustodian);
        assertEq(asset.owner(), custodian);

        vm.prank(newCustodian);
        asset.acceptOwnership();
        assertEq(asset.owner(), newCustodian);
    }

    function test_CannotRemintFulfilledBurnedTokenId() public {
        vm.prank(alice);
        asset.requestClaim(1, keccak256("order-42"));

        vm.prank(custodian);
        asset.fulfillClaim(1, keccak256("signed-proof"));

        assertEq(uint8(asset.redemptionState(1)), uint8(IERC721Custodied.RedemptionState.FULFILLED));
        assertEq(asset.assetCommitment(1), SERIAL_HASH);

        // Re-minting with bytes32(0) must revert and preserve FULFILLED + original commitment
        vm.prank(custodian);
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC721Custodied.InvalidState.selector,
                1,
                IERC721Custodied.RedemptionState.FULFILLED
            )
        );
        asset.mint(bob, 1, bytes32(0));

        // Re-minting with a new commitment must also revert
        vm.prank(custodian);
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC721Custodied.InvalidState.selector,
                1,
                IERC721Custodied.RedemptionState.FULFILLED
            )
        );
        asset.mint(bob, 1, keccak256("ROLEX-126500LN-0002"));

        // Re-minting via mintAndClaim must also revert
        vm.prank(saleContract);
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC721Custodied.InvalidState.selector,
                1,
                IERC721Custodied.RedemptionState.FULFILLED
            )
        );
        asset.mintAndClaim(bob, 1, bytes32(0), keccak256("direct-claim-2"));

        assertEq(uint8(asset.redemptionState(1)), uint8(IERC721Custodied.RedemptionState.FULFILLED));
        assertEq(asset.assetCommitment(1), SERIAL_HASH);
    }
}
