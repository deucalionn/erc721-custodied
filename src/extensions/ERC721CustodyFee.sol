// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ERC721Custodied} from "../core/ERC721Custodied.sol";
import {IERC721CustodyFee} from "./IERC721CustodyFee.sol";

/// @title ERC721CustodyFee
/// @notice Optional extension to ERC721Custodied adding prepaid multi-token custody fees.
///         Overdue tokens revert on transfers, sales, and redemption claims without
///         violating ERC-5192's event-driven `locked()` semantics.
abstract contract ERC721CustodyFee is ERC721Custodied, ReentrancyGuard, IERC721CustodyFee {
    using SafeERC20 for IERC20;

    uint64 public immutable periodDuration;

    // Accepted ERC-20 payment tokens -> fee per custody period (0 = disabled)
    mapping(address token => uint256 fee) public feePerPeriod;
    uint256 public activePaymentTokenCount;

    mapping(uint256 tokenId => uint64) private _paidUntil;

    error CustodyFeeOverdue(uint256 tokenId);
    error UnsupportedPaymentToken(address token);
    error CannotDisableLastPaymentToken();
    error InvalidPeriodDuration();
    error ZeroPayment();

    constructor(
        string memory name_,
        string memory symbol_,
        address custodian_,
        uint64 periodDuration_,
        uint64 claimTimeout_,
        bool burnOnFulfill_
    ) ERC721Custodied(name_, symbol_, custodian_, claimTimeout_, burnOnFulfill_) {
        if (periodDuration_ == 0) revert InvalidPeriodDuration();
        periodDuration = periodDuration_;
    }

    /// @notice Enable or update an accepted ERC-20 payment token (set fee to 0 to disable).
    ///         Reverts if attempting to disable the last active payment token.
    function setPaymentToken(address token, uint256 fee) external onlyOwner {
        uint256 previous = feePerPeriod[token];
        if (previous == 0 && fee > 0) {
            activePaymentTokenCount += 1;
        } else if (previous > 0 && fee == 0) {
            if (activePaymentTokenCount <= 1) revert CannotDisableLastPaymentToken();
            activePaymentTokenCount -= 1;
        }
        feePerPeriod[token] = fee;
        emit PaymentTokenUpdated(token, fee);
    }

    function paidUntil(uint256 tokenId) external view returns (uint64) {
        _requireOwned(tokenId);
        return _paidUntil[tokenId];
    }

    /// @notice True when an ACTIVE token's prepaid custody period has expired.
    function isCustodyOverdue(uint256 tokenId) public view returns (bool) {
        _requireOwned(tokenId);
        return _states[tokenId] == RedemptionState.ACTIVE && block.timestamp > _paidUntil[tokenId];
    }

    function custodyFeeDue(uint256 tokenId, address token) public view returns (uint256) {
        _requireOwned(tokenId);
        uint256 fee = feePerPeriod[token];
        if (fee == 0) revert UnsupportedPaymentToken(token);
        if (_states[tokenId] == RedemptionState.FULFILLED) return 0;
        return _overduePeriods(tokenId) * fee;
    }

    /// @notice Pay overdue custody periods plus optional `extraPeriods` in advance.
    ///         Always advances `paidUntil` strictly past `block.timestamp`.
    function payCustodyFee(uint256 tokenId, address token, uint256 extraPeriods) external nonReentrant {
        _requireOwned(tokenId);
        uint256 fee = feePerPeriod[token];
        if (fee == 0) revert UnsupportedPaymentToken(token);
        if (_states[tokenId] == RedemptionState.FULFILLED) {
            revert InvalidState(tokenId, RedemptionState.FULFILLED);
        }

        uint256 overdue = _overduePeriods(tokenId);
        uint256 totalPeriods = overdue + extraPeriods;
        if (totalPeriods == 0) revert ZeroPayment();

        uint256 amount = totalPeriods * fee;
        _paidUntil[tokenId] = uint64(uint256(_paidUntil[tokenId]) + totalPeriods * periodDuration);

        IERC20(token).safeTransferFrom(msg.sender, owner(), amount);

        emit CustodyFeePaid(tokenId, msg.sender, token, amount, _paidUntil[tokenId]);
    }

    function requestClaim(uint256 tokenId, bytes32 claimDataHash) public virtual override {
        if (isCustodyOverdue(tokenId)) revert CustodyFeeOverdue(tokenId);
        super.requestClaim(tokenId, claimDataHash);
    }

    function supportsInterface(bytes4 interfaceId) public view virtual override(ERC721Custodied, IERC165) returns (bool) {
        return
            interfaceId == type(IERC721CustodyFee).interfaceId ||
            super.supportsInterface(interfaceId);
    }

    /// @dev Mint a custodied asset with `initialPeriods` of prepaid custody and optional `commitment`.
    function _mintCustodiedWithFee(
        address to,
        uint256 tokenId,
        bytes32 commitment,
        uint256 initialPeriods
    ) internal {
        uint64 until = uint64(block.timestamp + initialPeriods * periodDuration);
        _paidUntil[tokenId] = until;
        emit CustodyPaidUntilInitialized(tokenId, until);
        _mintCustodied(to, tokenId, commitment);
    }

    /// @dev Immediate redemption mint: zero custody periods prepaid.
    function _mintAndClaimCustodied(
        address to,
        uint256 tokenId,
        bytes32 commitment,
        bytes32 claimDataHash
    ) internal virtual override {
        uint64 until = uint64(block.timestamp);
        _paidUntil[tokenId] = until;
        emit CustodyPaidUntilInitialized(tokenId, until);
        super._mintAndClaimCustodied(to, tokenId, commitment, claimDataHash);
    }

    function _update(address to, uint256 tokenId, address auth) internal virtual override returns (address) {
        address from = _ownerOf(tokenId);
        if (from != address(0) && to != address(0) && isCustodyOverdue(tokenId)) {
            revert CustodyFeeOverdue(tokenId);
        }
        if (from != address(0) && to == address(0) && _states[tokenId] == RedemptionState.ACTIVE) {
            delete _paidUntil[tokenId];
        }
        return super._update(to, tokenId, auth);
    }

    function _overduePeriods(uint256 tokenId) internal view returns (uint256) {
        uint64 paid = _paidUntil[tokenId];
        if (block.timestamp <= paid) return 0;
        uint256 elapsed = block.timestamp - paid;
        // Strictly advances paidUntil past block.timestamp even on exact multiples of periodDuration
        return (elapsed / periodDuration) + 1;
    }
}
