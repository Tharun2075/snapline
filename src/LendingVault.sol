// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";

/// @notice The reserves view of the pool that both this vault and Snapline read.
interface IReservesPair {
    function token0() external view returns (IERC20);
    function token1() external view returns (IERC20);
    function getReserves() external view returns (uint112, uint112, uint32);
}

/// @title LendingVault
/// @notice A deliberately naive lending market for the demo: it prices collateral (the pair's token0) from the
///         SPOT reserves of the same pair Snapline watches, and lends token1 up to `ltvBps` of that value. One
///         manipulation swap on the pair therefore raises every borrower's limit, which is the classic spot-oracle
///         over-borrow. Pause and auth are copied from `ProtectedVault`, so Snapline drives it unchanged; a copy
///         deployed with `snapline_ = 0x...dEaD` is the unprotected control.
/// @dev Do not price collateral from spot reserves in a real market. This contract exists to show what Snapline
///      limits, not as a lending design.
contract LendingVault is AbstractCallback, Ownable, Pausable {
    using SafeERC20 for IERC20;

    uint8 public constant REASON_MANUAL = 0;
    uint8 public constant REASON_PRICE = 1;
    uint8 public constant REASON_DEPTH = 2;
    uint8 public constant REASON_PRICE_AND_DEPTH = 3;

    uint8 public constant CONFLICT_ALREADY_PAUSED = 1;
    uint8 public constant CONFLICT_STALE_EPOCH = 2;
    uint8 public constant CONFLICT_WATCH_INACTIVE = 3;

    uint256 public constant BPS = 10_000;

    IReservesPair public immutable pair;
    IERC20 public immutable collateralToken; // pair.token0
    IERC20 public immutable debtToken; // pair.token1
    uint256 public immutable ltvBps;

    uint256 public lastEpoch;
    mapping(uint256 watchId => bool) public watchActive;
    mapping(address account => uint256) public collateralOf;
    mapping(address account => uint256) public debtOf;
    uint256 public totalDebt;
    uint256 public totalWrittenOff;

    event VaultPaused(uint256 indexed watchId, uint256 indexed epoch, uint256 price, uint8 reason);
    event VaultUnpaused(address indexed by, uint256 indexed epoch);
    event Conflict(uint256 indexed watchId, uint256 indexed epoch, uint8 code);
    event WatchSet(uint256 indexed watchId, bool active);
    event CollateralDeposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount, uint256 spotPrice);
    event Repaid(address indexed account, uint256 amount);
    event Supplied(address indexed by, uint256 amount);
    event WrittenOff(address indexed account, uint256 debt, uint256 collateral);

    error ExceedsLimit(uint256 requested, uint256 available);
    error BadLtv();

    constructor(IPayable callbackProxy_, address snapline_, IReservesPair pair_, uint256 ltvBps_, uint256 watchId_)
        payable
        AbstractCallback(callbackProxy_, snapline_)
        Ownable(msg.sender)
    {
        if (ltvBps_ == 0 || ltvBps_ >= BPS) revert BadLtv();
        pair = pair_;
        collateralToken = pair_.token0();
        debtToken = pair_.token1();
        ltvBps = ltvBps_;
        watchActive[watchId_] = true;
        emit WatchSet(watchId_, true);
    }

    // ------------------------------------------------------------------ callback path (same as ProtectedVault)

    /// @notice Called by the Reactive callback proxy on behalf of Snapline. Compare-and-set: a duplicate, stale or
    ///         retired-watch call emits `Conflict` and returns false instead of reverting.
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

    function ownerPause() external onlyOwner {
        _pause();
        emit VaultPaused(0, lastEpoch, 0, REASON_MANUAL);
    }

    function unpause() external onlyOwner {
        _unpause();
        emit VaultUnpaused(msg.sender, lastEpoch);
    }

    function retireWatch(uint256 watchId_) external onlyOwner {
        watchActive[watchId_] = false;
        emit WatchSet(watchId_, false);
    }

    /// @notice Close an account the protocol cannot recover: the debt is booked as a loss and the collateral is
    ///         seized to the owner. The demo uses it to measure the bad debt left by each run and start clean.
    function writeOff(address account_) external onlyOwner {
        uint256 debt = debtOf[account_];
        uint256 coll = collateralOf[account_];
        debtOf[account_] = 0;
        collateralOf[account_] = 0;
        totalDebt -= debt;
        totalWrittenOff += debt;
        collateralToken.safeTransfer(msg.sender, coll);
        emit WrittenOff(account_, debt, coll);
    }

    function coverDebt() external {
        _coverDebt();
    }

    // ------------------------------------------------------------------ market

    /// @notice Spot price of one collateral unit in debt units, 1e18-scaled: `reserve1 * 1e18 / reserve0`.
    ///         The same formula Snapline uses on the pair's Sync events.
    function spotPrice() public view returns (uint256) {
        (uint112 r0, uint112 r1,) = pair.getReserves();
        return r0 == 0 ? 0 : uint256(r1) * 1e18 / r0;
    }

    /// @notice What `account_` may still borrow at the current spot price.
    function available(address account_) public view returns (uint256) {
        uint256 limit = collateralOf[account_] * spotPrice() / 1e18 * ltvBps / BPS;
        uint256 debt = debtOf[account_];
        return limit > debt ? limit - debt : 0;
    }

    /// @notice Lender liquidity: anyone may add debt tokens for borrowers to draw.
    function supply(uint256 amount_) external {
        debtToken.safeTransferFrom(msg.sender, address(this), amount_);
        emit Supplied(msg.sender, amount_);
    }

    function depositCollateral(uint256 amount_) external whenNotPaused {
        collateralOf[msg.sender] += amount_;
        collateralToken.safeTransferFrom(msg.sender, address(this), amount_);
        emit CollateralDeposited(msg.sender, amount_);
    }

    function borrow(uint256 amount_) public virtual whenNotPaused {
        uint256 avail = available(msg.sender);
        if (amount_ > avail) revert ExceedsLimit(amount_, avail);
        debtOf[msg.sender] += amount_;
        totalDebt += amount_;
        debtToken.safeTransfer(msg.sender, amount_);
        emit Borrowed(msg.sender, amount_, spotPrice());
    }

    /// @notice Repay stays open while paused so honest borrowers can always reduce their debt.
    function repay(uint256 amount_) external {
        debtOf[msg.sender] -= amount_;
        totalDebt -= amount_;
        debtToken.safeTransferFrom(msg.sender, address(this), amount_);
        emit Repaid(msg.sender, amount_);
    }
}
