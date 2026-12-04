// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

/// @title IERC721CustodyFee
/// @notice Optional extension to IERC721Custodied adding prepaid multi-token custody fees.
///         Overdue tokens are blocked from transfers and claims via `isCustodyOverdue`,
///         keeping ERC-5192 `locked()` strictly event-driven.
interface IERC721CustodyFee is IERC165 {
    event CustodyPaidUntilInitialized(uint256 indexed tokenId, uint64 paidUntil);
    event CustodyFeePaid(
        uint256 indexed tokenId,
        address indexed payer,
        address indexed token,
        uint256 amount,
        uint64 paidUntil
    );
    event PaymentTokenUpdated(address indexed token, uint256 feePerPeriod);

    function paidUntil(uint256 tokenId) external view returns (uint64);
    function isCustodyOverdue(uint256 tokenId) external view returns (bool);
    function custodyFeeDue(uint256 tokenId, address token) external view returns (uint256 amount);
    function payCustodyFee(uint256 tokenId, address token, uint256 extraPeriods) external;
}
