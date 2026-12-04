// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC5192} from "./IERC5192.sol";

/// @title IERC721Custodied
/// @notice Core ERC-721 extension for custodied physical assets with asynchronous redemption
///         and ERC-5192 compatible transfer locking.
interface IERC721Custodied is IERC721, IERC5192 {
    enum RedemptionState {
        ACTIVE,
        CLAIM_REQUESTED,
        IN_PROGRESS,
        FULFILLED
    }

    // Optional physical asset commitment emitted at mint when non-zero
    event AssetCommitted(uint256 indexed tokenId, bytes32 assetCommitment);

    // Redemption lifecycle events
    event ClaimRequested(uint256 indexed tokenId, address indexed holder, bytes32 claimDataHash);
    event ClaimInProgress(uint256 indexed tokenId, bytes32 referenceHash);
    event ClaimFulfilled(uint256 indexed tokenId, bytes32 proofHash, bool burned);
    event ClaimCancelled(uint256 indexed tokenId, address indexed cancelledBy);

    function redemptionState(uint256 tokenId) external view returns (RedemptionState);
    function assetCommitment(uint256 tokenId) external view returns (bytes32);

    function requestClaim(uint256 tokenId, bytes32 claimDataHash) external;
    function markInProgress(uint256 tokenId, bytes32 referenceHash) external;
    function fulfillClaim(uint256 tokenId, bytes32 proofHash) external;
    function cancelClaim(uint256 tokenId) external;
}
