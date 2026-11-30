// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {LendingVault, IReservesPair} from "./LendingVault.sol";

/// @title RateLimitedLendingVault
/// @notice `LendingVault` plus a vault-wide cap on how much may be borrowed per block (all borrowers together).
///         Snapline's pause is asynchronous: it lands a few blocks after the swap that trips it. The cap turns that
///         window into a hard bound: between the manipulation swap (block S) and the pause (block P) at most
///         `maxBorrowPerBlock * (P - S + 1)` can leave the vault, however the attacker sizes or splits the borrows.
///         Without a pause the cap only slows the drain, so the unprotected control still loses everything.
/// @dev The cap bounds a same-block or same-transaction (flash-style) attack to one block's room as well, but the
///      pause cannot stop it: no after-the-fact reaction can.
contract RateLimitedLendingVault is LendingVault {
    uint256 public immutable maxBorrowPerBlock;
    uint256 public lastBorrowBlock;
    uint256 public borrowedInBlock;

    error BadCap();
    error BlockCapReached(uint256 requested, uint256 room);
    error NothingToBorrow();

    constructor(
        IPayable callbackProxy_,
        address snapline_,
        IReservesPair pair_,
        uint256 ltvBps_,
        uint256 watchId_,
        uint256 maxBorrowPerBlock_
    ) payable LendingVault(callbackProxy_, snapline_, pair_, ltvBps_, watchId_) {
        if (maxBorrowPerBlock_ == 0) revert BadCap();
        maxBorrowPerBlock = maxBorrowPerBlock_;
    }

    /// @notice What may still be borrowed in the current block, by anyone.
    function blockRoom() public view returns (uint256) {
        return block.number == lastBorrowBlock ? maxBorrowPerBlock - borrowedInBlock : maxBorrowPerBlock;
    }

    function borrow(uint256 amount_) public override whenNotPaused {
        uint256 room = blockRoom();
        if (amount_ > room) revert BlockCapReached(amount_, room);
        if (block.number != lastBorrowBlock) {
            lastBorrowBlock = block.number;
            borrowedInBlock = 0;
        }
        borrowedInBlock += amount_;
        super.borrow(amount_);
    }

    /// @notice Borrow the most this block allows: min(own limit at spot, the block's remaining room). The demo's
    ///         worst-case attacker calls it every block, so no off-chain sizing can make it under-borrow.
    function borrowMax() external returns (uint256 amount) {
        amount = available(msg.sender);
        uint256 room = blockRoom();
        if (room < amount) amount = room;
        if (amount == 0 && !paused()) revert NothingToBorrow();
        borrow(amount);
    }
}
