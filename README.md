# ERC721Custodied — Custodied Physical Asset Redemption

Minimal Foundry prototype for an ERC-721 standard covering custodied physical assets
(vaulted wine, gemstones, watches, collectibles) with asynchronous redemption.

## Modular Architecture (ERC-165)
1. **Core (`src/core/`: `IERC5192.sol`, `IERC721Custodied.sol`, `ERC721Custodied.sol`)**
   - ERC-165 IDs: `IERC721Custodied` (`0x2d8d6eb0`), `IERC5192` (`0xb45a3c0e`).
   - Async state machine: `ACTIVE -> CLAIM_REQUESTED -> IN_PROGRESS -> FULFILLED` (or `CLAIM_REQUESTED -> FULFILLED` for direct handover).
   - Strict event-driven ERC-5192 transfer locking during redemption (and permanently Soulbound if `burnOnFulfill == false`).
   - Optional physical `assetCommitment` at mint (`bytes32(0)` if unset), non-zero `claimDataHash` (no PII on-chain), single-token approval cleared on claim.
   - `Ownable2Step` custodian governance and holder self-cancel after `claimTimeout` in `CLAIM_REQUESTED`.
2. **Optional Extension (`src/extensions/`: `IERC721CustodyFee.sol`, `ERC721CustodyFee.sol`)**
   - ERC-165 ID: `IERC721CustodyFee` (`0x9c736799`).
   - Prepaid multi-token custody fees (`paidUntil`, `isCustodyOverdue`, `custodyFeeDue`, `payCustodyFee` with `ReentrancyGuard`).
   - Blocks transfers, sales, and claims via `isCustodyOverdue` without violating ERC-5192 `locked()` event semantics; prevents disabling the last active payment token.

Tests mirror this split in `test/core/` and `test/extensions/`.
Full EIP-1 specification draft: `ERC-DRAFT.md`.
Discussion thread: [Ethereum Magicians](https://ethereum-magicians.org/t/draft-erc-custodied-physical-asset-redemption-erc721custodied/30611).

## Commands
```bash
forge build
forge test -vv
```
