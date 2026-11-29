// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";

/// @title ProtectedVault
/// @author Tharun Reddy Kandukuri
/// @notice Destination contract (Unichain Sepolia, 1301). A plain token vault whose deposits and withdrawals
///         stop the moment Snapline's callback lands. Pausing by callback is compare-and-set on
///         (paused, lastEpoch, watch active); anything that fails that check is a no-op that emits `Conflict`
///         and never reverts, so duplicate or stale callbacks cost gas but change nothing.
///         Un-pausing is human only: there is no callback path to `unpause()`.
/// @dev Non-custodial toward Snapline: the reactive side can only call `pause()`; funds move only by the
///      depositor's own `withdraw()` while unpaused.
contract ProtectedVault is AbstractCallback, Ownable, Pausable {
    using SafeERC20 for IERC20;

    /// @notice Why a pause was requested (matches `Snapline.Reason`).
    uint8 public constant REASON_MANUAL = 0;
    /// @notice Pool price moved past the deviation threshold.
    uint8 public constant REASON_PRICE = 1;
    /// @notice Pool depth fell past the depth-drop threshold.
    uint8 public constant REASON_DEPTH = 2;
    /// @notice Both price and depth thresholds were crossed by the same event.
    uint8 public constant REASON_PRICE_AND_DEPTH = 3;

    /// @notice Conflict codes for a rejected `pause()` callback.
    uint8 public constant CONFLICT_ALREADY_PAUSED = 1;
    /// @notice The callback's epoch is not newer than the last applied epoch.
    uint8 public constant CONFLICT_STALE_EPOCH = 2;
    /// @notice The callback's watch was retired by the owner.
    uint8 public constant CONFLICT_WATCH_INACTIVE = 3;

    /// @notice Token held by the vault.
    IERC20 public immutable asset;

    /// @notice Highest epoch applied by a callback pause. A callback must carry a strictly greater epoch.
    uint256 public lastEpoch;
    /// @notice Watch ids allowed to pause this vault.
    mapping(uint256 watchId => bool) public watchActive;
    /// @notice Per-depositor balances.
    mapping(address account => uint256) public balanceOf;
    /// @notice Sum of all deposits.
    uint256 public totalDeposits;

    /// @notice Emitted on every pause (callback or owner). Snapline subscribes to it as its feedback signal.
    /// @param watchId Watch that caused the pause (0 for a manual owner pause).
    /// @param epoch Epoch of the pause (for a manual pause, the current `lastEpoch`).
    /// @param price Pool price observed by Snapline (18-decimal token1 per token0; 0 for manual).
    /// @param reason One of the REASON_* constants.
    event VaultPaused(uint256 indexed watchId, uint256 indexed epoch, uint256 price, uint8 reason);
    /// @notice Emitted when the owner un-pauses. Snapline subscribes to it to re-arm.
    /// @param by Account that un-paused.
    /// @param epoch `lastEpoch` at the time of un-pausing.
    event VaultUnpaused(address indexed by, uint256 indexed epoch);
    /// @notice A pause callback that failed compare-and-set. Nothing changed; a human should look.
    /// @param watchId Watch id carried by the callback.
    /// @param epoch Epoch carried by the callback.
    /// @param code One of the CONFLICT_* constants.
    event Conflict(uint256 indexed watchId, uint256 indexed epoch, uint8 code);
    /// @notice Watch registered or retired.
    /// @param watchId Watch id.
    /// @param active New state.
    event WatchSet(uint256 indexed watchId, bool active);
    /// @notice Deposit made.
    event Deposited(address indexed account, uint256 amount);
    /// @notice Withdrawal made.
    event Withdrawn(address indexed account, uint256 amount);

    /// @param callbackProxy_ Reactive callback proxy on this chain (Unichain Sepolia:
    ///        0x775c9B990ADe401060B78D0e98684eEf8d2466C1).
    /// @param snapline_ Address of the Snapline reactive contract on Lasna. Immutable: a wrong value means
    ///        redeploying the vault.
    /// @param asset_ Token the vault holds.
    /// @param watchId_ First watch id allowed to pause the vault.
    constructor(IPayable callbackProxy_, address snapline_, IERC20 asset_, uint256 watchId_)
        payable
        AbstractCallback(callbackProxy_, snapline_)
        Ownable(msg.sender)
    {
        asset = asset_;
        watchActive[watchId_] = true;
        emit WatchSet(watchId_, true);
    }

    // ------------------------------------------------------------------ callback path

    /// @notice Callback entry point. Only the callback proxy may call it, and only for callbacks requested by
    ///         the authorized Snapline contract; anything else reverts (spoofing is refused loudly).
    ///         Past that gate it is compare-and-set: requires not paused, `epoch_ > lastEpoch` and an active
    ///         watch. On a miss it emits `Conflict` and returns without reverting.
    /// @param rvmSender_ Overwritten by Reactive Network with the requesting reactive contract's address.
    /// @param watchId_ Watch that fired.
    /// @param epoch_ Epoch of the trip, strictly increasing per watch.
    /// @param observedPrice_ Pool price Snapline saw (18-decimal token1 per token0).
    /// @param reason_ One of the REASON_* constants.
    /// @return applied True when the vault changed state.
    function pause(
        address rvmSender_,
        uint256 watchId_,
        uint256 epoch_,
        uint256 observedPrice_,
        uint8 reason_
    ) external onlyServiceProvider onlyCallbackSender(rvmSender_) returns (bool applied) {
        uint8 code = 0;
        if (paused()) code = CONFLICT_ALREADY_PAUSED;
        else if (epoch_ <= lastEpoch) code = CONFLICT_STALE_EPOCH;
        else if (!watchActive[watchId_]) code = CONFLICT_WATCH_INACTIVE;

        if (code != 0) {
            emit Conflict(watchId_, epoch_, code);
            return false;
        }
        lastEpoch = epoch_;
        _pause();
        emit VaultPaused(watchId_, epoch_, observedPrice_, reason_);
        return true;
    }

    // ------------------------------------------------------------------ human controls

    /// @notice Owner pauses directly (an edit from outside the reactive loop). Does not change `lastEpoch`.
    function ownerPause() external onlyOwner {
        _pause();
        emit VaultPaused(0, lastEpoch, 0, REASON_MANUAL);
    }

    /// @notice Owner un-pauses after review. The only way out of a pause.
    function unpause() external onlyOwner {
        _unpause();
        emit VaultUnpaused(msg.sender, lastEpoch);
    }

    /// @notice Owner retires a watch; in-flight callbacks for it become no-ops (`Conflict`).
    /// @param watchId_ Watch id to retire.
    function retireWatch(uint256 watchId_) external onlyOwner {
        watchActive[watchId_] = false;
        emit WatchSet(watchId_, false);
    }

    /// @notice Settles any debt owed to the callback proxy from this contract's own balance.
    ///         Fund first with `depositTo(vault)` on the proxy, or by sending native gas to this contract.
    function coverDebt() external {
        _coverDebt();
    }

    // ------------------------------------------------------------------ vault

    /// @notice Deposits `amount_` of `asset` (needs prior approval). Blocked while paused.
    /// @param amount_ Amount to deposit.
    function deposit(uint256 amount_) external whenNotPaused {
        balanceOf[msg.sender] += amount_;
        totalDeposits += amount_;
        asset.safeTransferFrom(msg.sender, address(this), amount_);
        emit Deposited(msg.sender, amount_);
    }

    /// @notice Withdraws `amount_` of the caller's own deposit. Blocked while paused.
    /// @param amount_ Amount to withdraw.
    function withdraw(uint256 amount_) external whenNotPaused {
        balanceOf[msg.sender] -= amount_;
        totalDeposits -= amount_;
        asset.safeTransfer(msg.sender, amount_);
        emit Withdrawn(msg.sender, amount_);
    }
}
