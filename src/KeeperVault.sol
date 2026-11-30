// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {ProtectedVault} from "./ProtectedVault.sol";

/// @title KeeperVault
/// @author Tharun Reddy Kandukuri
/// @notice Baseline for the keeper comparison: the same ProtectedVault code, but the pause comes from an
///         off-chain keeper bot (one EOA) instead of a Reactive callback. The callback path is disabled by
///         binding it to the 0x...dEaD sender, exactly like the control vault. Un-pausing stays owner only.
/// @dev The keeper can only pause; it cannot un-pause, withdraw or change anything else.
contract KeeperVault is ProtectedVault {
    /// @notice Callback sender that no reactive contract can ever be, so no callback can pause this vault.
    address public constant NO_REACTIVE_SENDER = 0x000000000000000000000000000000000000dEaD;

    /// @notice The keeper bot's address, the only account (besides the owner) that can pause.
    address public immutable keeper;

    /// @notice A keeper pause was applied.
    /// @param keeper Keeper that paused.
    /// @param price Pool price the keeper saw (18-decimal token1 per token0).
    /// @param reason One of the REASON_* constants.
    event KeeperPaused(address indexed keeper, uint256 price, uint8 reason);

    /// @notice Caller is not the keeper.
    error NotKeeper();

    /// @param callbackProxy_ Reactive callback proxy on this chain (kept so the code path matches ProtectedVault).
    /// @param asset_ Token the vault holds.
    /// @param keeper_ Keeper bot address.
    constructor(IPayable callbackProxy_, IERC20 asset_, address keeper_)
        payable
        ProtectedVault(callbackProxy_, NO_REACTIVE_SENDER, asset_, 0)
    {
        keeper = keeper_;
    }

    /// @notice Keeper pause. Same compare-and-set idea as the callback: if already paused, a no-op that
    ///         emits `Conflict` and does not revert.
    /// @param observedPrice_ Pool price the keeper saw.
    /// @param reason_ One of the REASON_* constants.
    /// @return applied True when the vault changed state.
    function keeperPause(uint256 observedPrice_, uint8 reason_) external returns (bool applied) {
        if (msg.sender != keeper) revert NotKeeper();
        if (paused()) {
            emit Conflict(0, lastEpoch, CONFLICT_ALREADY_PAUSED);
            return false;
        }
        _pause();
        emit KeeperPaused(msg.sender, observedPrice_, reason_);
        emit VaultPaused(0, lastEpoch, observedPrice_, reason_);
        return true;
    }
}
