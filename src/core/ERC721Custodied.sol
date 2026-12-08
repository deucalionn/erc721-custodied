// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721Utils} from "@openzeppelin/contracts/token/ERC721/utils/ERC721Utils.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IERC721Custodied} from "./IERC721Custodied.sol";
import {IERC5192} from "./IERC5192.sol";

/// @title ERC721Custodied
/// @notice Core abstract implementation for custodied physical asset collections
///         with asynchronous redemption and strict ERC-5192 transfer locking.
abstract contract ERC721Custodied is ERC721, Ownable2Step, IERC721Custodied {
    uint64 public immutable claimTimeout;
    bool public immutable burnOnFulfill;

    mapping(uint256 tokenId => RedemptionState) internal _states;
    mapping(uint256 tokenId => uint64) internal _claimRequestedAt;
    mapping(uint256 tokenId => bytes32) internal _assetCommitments;

    error TokenLocked(uint256 tokenId);
    error InvalidState(uint256 tokenId, RedemptionState current);
    error InvalidClaimData();
    error NotTokenHolder(uint256 tokenId);
    error UnauthorizedCancel(uint256 tokenId);

    constructor(
        string memory name_,
        string memory symbol_,
        address custodian_,
        uint64 claimTimeout_,
        bool burnOnFulfill_
    ) ERC721(name_, symbol_) Ownable(custodian_) {
        claimTimeout = claimTimeout_;
        burnOnFulfill = burnOnFulfill_;
    }

    function redemptionState(uint256 tokenId) public view returns (RedemptionState) {
        RedemptionState state = _states[tokenId];
        if (_ownerOf(tokenId) == address(0) && state != RedemptionState.FULFILLED) {
            revert ERC721NonexistentToken(tokenId);
        }
        return state;
    }

    /// @notice Optional on-chain commitment (serial, vault seal, certificate hash) set at mint.
    function assetCommitment(uint256 tokenId) public view returns (bytes32) {
        if (_ownerOf(tokenId) == address(0) && _states[tokenId] != RedemptionState.FULFILLED) {
            revert ERC721NonexistentToken(tokenId);
        }
        return _assetCommitments[tokenId];
    }

    /// @notice ERC-5192: locked during redemption and permanently locked if kept as a FULFILLED certificate.
    function locked(uint256 tokenId) public view virtual returns (bool) {
        _requireOwned(tokenId);
        RedemptionState state = _states[tokenId];
        return
            state == RedemptionState.CLAIM_REQUESTED ||
            state == RedemptionState.IN_PROGRESS ||
            state == RedemptionState.FULFILLED;
    }

    /// @notice Holder requests physical redemption (delivery or in-person pickup).
    ///         Clears single-token approval and locks transfers/sales via ERC-5192.
    /// @param claimDataHash Non-zero salted hash/commitment of off-chain claim details (no PII on-chain).
    function requestClaim(uint256 tokenId, bytes32 claimDataHash) public virtual {
        if (ownerOf(tokenId) != msg.sender) revert NotTokenHolder(tokenId);
        if (claimDataHash == bytes32(0)) revert InvalidClaimData();
        if (_states[tokenId] != RedemptionState.ACTIVE) {
            revert InvalidState(tokenId, _states[tokenId]);
        }

        // Clear any pending single-token approval and emit Approval(owner, address(0), tokenId)
        _approve(address(0), tokenId, address(0), true);

        _states[tokenId] = RedemptionState.CLAIM_REQUESTED;
        _claimRequestedAt[tokenId] = uint64(block.timestamp);

        emit ClaimRequested(tokenId, msg.sender, claimDataHash);
        emit Locked(tokenId);
    }

    /// @notice Custodian marks the claim as in progress (e.g. shipped or scheduled for pickup).
    function markInProgress(uint256 tokenId, bytes32 referenceHash) external onlyOwner {
        if (_states[tokenId] != RedemptionState.CLAIM_REQUESTED) {
            revert InvalidState(tokenId, _states[tokenId]);
        }
        _states[tokenId] = RedemptionState.IN_PROGRESS;
        emit ClaimInProgress(tokenId, referenceHash);
    }

    /// @notice Custodian finalizes redemption, either burning the token or keeping a permanently
    ///         locked (Soulbound) FULFILLED certificate.
    function fulfillClaim(uint256 tokenId, bytes32 proofHash) external onlyOwner {
        RedemptionState state = _states[tokenId];
        if (state != RedemptionState.CLAIM_REQUESTED && state != RedemptionState.IN_PROGRESS) {
            revert InvalidState(tokenId, state);
        }

        _states[tokenId] = RedemptionState.FULFILLED;
        if (burnOnFulfill) {
            _burn(tokenId);
        }
        // When !burnOnFulfill, the token stays locked (Soulbound) so it cannot be resold as an active vaulted asset.
        emit ClaimFulfilled(tokenId, proofHash, burnOnFulfill);
    }

    /// @notice Cancel a pending claim. Custodian can cancel anytime before fulfillment;
    ///         holder can self-cancel if the custodian hasn't marked it IN_PROGRESS before `claimTimeout`.
    function cancelClaim(uint256 tokenId) external {
        RedemptionState state = _states[tokenId];
        if (state != RedemptionState.CLAIM_REQUESTED && state != RedemptionState.IN_PROGRESS) {
            revert InvalidState(tokenId, state);
        }

        bool isCustodian = msg.sender == owner();
        bool isHolderAfterTimeout =
            msg.sender == ownerOf(tokenId) &&
            state == RedemptionState.CLAIM_REQUESTED &&
            block.timestamp >= _claimRequestedAt[tokenId] + claimTimeout;

        if (!isCustodian && !isHolderAfterTimeout) revert UnauthorizedCancel(tokenId);

        _states[tokenId] = RedemptionState.ACTIVE;
        _claimRequestedAt[tokenId] = 0;

        emit ClaimCancelled(tokenId, msg.sender);
        emit Unlocked(tokenId);
    }

    function supportsInterface(bytes4 interfaceId) public view virtual override(ERC721, IERC165) returns (bool) {
        return
            interfaceId == type(IERC721Custodied).interfaceId ||
            interfaceId == type(IERC5192).interfaceId ||
            super.supportsInterface(interfaceId);
    }

    /// @dev Mint a custodied physical asset in ACTIVE state with an optional `commitment` (bytes32(0) if none).
    function _mintCustodied(address to, uint256 tokenId, bytes32 commitment) internal {
        _mint(to, tokenId);
        _states[tokenId] = RedemptionState.ACTIVE;
        if (commitment != bytes32(0)) {
            _assetCommitments[tokenId] = commitment;
            emit AssetCommitted(tokenId, commitment);
        }
        ERC721Utils.checkOnERC721Received(_msgSender(), address(0), to, tokenId, "");
    }

    /// @dev Mint a token directly in CLAIM_REQUESTED state (immediate redemption, no custody period).
    function _mintAndClaimCustodied(
        address to,
        uint256 tokenId,
        bytes32 commitment,
        bytes32 claimDataHash
    ) internal virtual {
        if (claimDataHash == bytes32(0)) revert InvalidClaimData();
        _mint(to, tokenId);
        _states[tokenId] = RedemptionState.CLAIM_REQUESTED;
        _claimRequestedAt[tokenId] = uint64(block.timestamp);

        if (commitment != bytes32(0)) {
            _assetCommitments[tokenId] = commitment;
            emit AssetCommitted(tokenId, commitment);
        }

        emit ClaimRequested(tokenId, to, claimDataHash);
        emit Locked(tokenId);

        ERC721Utils.checkOnERC721Received(_msgSender(), address(0), to, tokenId, "");
    }

    /// @dev Child contracts overriding `_update` MUST call `super._update(to, tokenId, auth)`.
    function _update(address to, uint256 tokenId, address auth) internal virtual override returns (address) {
        address from = _ownerOf(tokenId);
        RedemptionState state = _states[tokenId];
        if (from == address(0) && to != address(0) && state == RedemptionState.FULFILLED) {
            revert InvalidState(tokenId, RedemptionState.FULFILLED);
        }
        if (from != address(0) && to != address(0) && locked(tokenId)) {
            revert TokenLocked(tokenId);
        }
        if (from != address(0) && to == address(0)) {
            if (
                state == RedemptionState.CLAIM_REQUESTED ||
                state == RedemptionState.IN_PROGRESS ||
                (!burnOnFulfill && state == RedemptionState.FULFILLED)
            ) {
                revert TokenLocked(tokenId);
            }
            if (state == RedemptionState.ACTIVE) {
                delete _assetCommitments[tokenId];
            }
        }
        return super._update(to, tokenId, auth);
    }
}
