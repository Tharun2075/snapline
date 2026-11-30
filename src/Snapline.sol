// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {AbstractReactive} from "@reactive/src/base/AbstractReactive.sol";

/// @title Snapline
/// @author Tharun Reddy Kandukuri
/// @notice Reactive contract (Reactive Lasna, 5318007). Watches every `Sync` of one UniswapV2-style pool on the
///         origin chain, recomputes price and depth from the post-event reserves, and when either moves past
///         its threshold it asks Reactive Network for a `pause()` callback to a ProtectedVault on the
///         destination chain. It also watches the vault's own `VaultPaused` / `VaultUnpaused` events, so it
///         stands down once the vault is paused (by it or by a human) and re-arms only after a human un-pause.
///         Snapline holds no user assets, trades nothing and can only ever request `pause()`.
/// @dev Reactive Omni model: no ReactVM copy and no `vm` flag. `react()` is an ordinary transaction sent by the
///      system contract to this very contract, so storage written in `react()` is the same storage the owner's
///      functions read. All decision state therefore lives here. `react()` never reverts on any input: every
///      filter is a non-reverting branch (a revert would still be billed).
contract Snapline is AbstractReactive, Ownable {
    /// @notice Lifecycle of the watch.
    /// @dev ARMED: evaluating events. TRIPPED: pause requested, waiting for the vault's `VaultPaused`.
    ///      PAUSED: vault confirmed paused; no callbacks until a human un-pauses it. RETIRED: unsubscribed.
    enum State {
        ARMED,
        TRIPPED,
        PAUSED,
        RETIRED
    }

    /// @notice keccak256("Sync(uint112,uint112)"), the UniswapV2 Sync event.
    uint256 public constant SYNC_TOPIC0 = uint256(keccak256("Sync(uint112,uint112)"));
    /// @notice keccak256("VaultPaused(uint256,uint256,uint256,uint8)") from ProtectedVault.
    uint256 public constant VAULT_PAUSED_TOPIC0 =
        uint256(keccak256("VaultPaused(uint256,uint256,uint256,uint8)"));
    /// @notice keccak256("VaultUnpaused(address,uint256)") from ProtectedVault.
    uint256 public constant VAULT_UNPAUSED_TOPIC0 = uint256(keccak256("VaultUnpaused(address,uint256)"));

    /// @notice Reactive Network ignores callback requests below this gas limit.
    uint64 public constant MIN_CALLBACK_GAS = 100_000;
    /// @notice Re-sends of the same-epoch pause while TRIPPED before Snapline gives up and waits for its owner.
    uint8 public constant MAX_RETRIES = 3;
    /// @notice Basis-point denominator.
    uint256 internal constant BPS = 10_000;

    uint8 internal constant REASON_PRICE = 1;
    uint8 internal constant REASON_DEPTH = 2;

    /// @notice Origin chain id (Base Sepolia 84532).
    uint256 public immutable originChainId;
    /// @notice Watched pool on the origin chain.
    address public immutable pair;
    /// @notice Destination chain id (Unichain Sepolia 1301).
    uint256 public immutable destinationChainId;
    /// @notice Watch id carried in every pause; the vault must list it as active.
    uint256 public immutable watchId;
    /// @notice Price move vs the reference that trips the wire, in bps.
    uint256 public immutable priceDeviationBps;
    /// @notice Depth (sqrt(reserve0 * reserve1)) drop vs the reference that trips the wire, in bps.
    uint256 public immutable depthDropBps;
    /// @notice Minimum seconds between reference refreshes while ARMED (limits slow step-by-step manipulation).
    uint256 public immutable refreshInterval;
    /// @notice Seconds to wait in TRIPPED before re-sending the same-epoch pause.
    uint256 public immutable retryAfter;
    /// @notice Gas limit of every pause callback.
    uint64 public immutable callbackGasLimit;

    /// @notice ProtectedVault on the destination chain (set once, after it is deployed).
    address public vault;
    /// @notice Current lifecycle state.
    State public state;
    /// @notice Highest epoch known, from our own trips or from the vault's events.
    uint256 public epoch;
    /// @notice True once a reference price and depth exist.
    bool public baselined;
    /// @notice Reference ("last confirmed") price, 18-decimal token1 per token0.
    uint256 public refPrice;
    /// @notice Reference depth.
    uint256 public refDepth;
    /// @notice Lasna timestamp of the last reference refresh.
    uint256 public refUpdatedAt;
    /// @notice Price from the latest Sync.
    uint256 public lastPrice;
    /// @notice Depth from the latest Sync.
    uint256 public lastDepth;
    /// @notice Lasna timestamp of the last pause request.
    uint256 public trippedAt;
    /// @notice Price carried by the open trip.
    uint256 public tripPrice;
    /// @notice Reason bits of the open trip (1 price, 2 depth, 3 both).
    uint8 public tripReason;
    /// @notice Re-sends used for the open trip.
    uint8 public retries;

    /// @notice A Sync was evaluated.
    event Observed(uint256 price, uint256 depth, uint256 priceMoveBps, uint256 depthDropBps, State state);
    /// @notice Reference price and depth changed.
    event Baseline(uint256 price, uint256 depth);
    /// @notice A pause callback was requested.
    /// @param epoch Epoch of the trip.
    /// @param reason 1 price, 2 depth, 3 both.
    /// @param price Observed price.
    /// @param originBlock Origin block of the event that tripped (for latency measurement).
    /// @param originTxHash Origin tx hash of the event that tripped.
    /// @param retry 0 for the first request, then 1..MAX_RETRIES.
    event Tripped(
        uint256 indexed epoch,
        uint8 reason,
        uint256 price,
        uint256 originBlock,
        uint256 originTxHash,
        uint8 retry
    );
    /// @notice The system contract refused the callback request; the trip stays open for a retry.
    event CallbackRequestFailed(uint256 indexed epoch);
    /// @notice The vault reported a pause (feedback hop).
    event VaultPauseSeen(uint256 indexed watchId, uint256 indexed epoch);
    /// @notice The vault reported a human un-pause; Snapline re-armed on fresh reserves.
    event Rearmed(uint256 indexed epoch);
    /// @notice Destination vault configured and its events subscribed.
    event VaultSet(address indexed vault);
    /// @notice Watch retired and all subscriptions removed.
    event Retired();

    error VaultAlreadySet();
    error ZeroAddress();
    error BadThreshold();
    error GasLimitTooLow();
    error NotTripped();
    error IsRetired();
    error BadSeed();

    /// @notice Deploys the watch and subscribes to the pool's Sync events. Send lREACT with the deployment
    ///         to fund reactive transactions.
    /// @param originChainId_ Origin chain id.
    /// @param pair_ Pool to watch.
    /// @param destinationChainId_ Destination chain id.
    /// @param watchId_ Watch id (must be active on the vault).
    /// @param priceDeviationBps_ Price threshold in bps (1..9999).
    /// @param depthDropBps_ Depth-drop threshold in bps (1..9999).
    /// @param refreshInterval_ Seconds between reference refreshes.
    /// @param retryAfter_ Seconds before a same-epoch re-send.
    /// @param callbackGasLimit_ Gas limit for the pause callback (>= 100000).
    /// @param seedPrice_ Reference price to start from (18-decimal token1 per token0, e.g. from the pool's
    ///        `getReserves()` at deploy time), so the first Sync after deploy can already trip.
    /// @param seedDepth_ Reference depth (sqrt(reserve0 * reserve1)) to start from. Both seeds zero: the
    ///        first Sync only sets the reference (the v1 behaviour).
    constructor(
        uint256 originChainId_,
        address pair_,
        uint256 destinationChainId_,
        uint256 watchId_,
        uint256 priceDeviationBps_,
        uint256 depthDropBps_,
        uint256 refreshInterval_,
        uint256 retryAfter_,
        uint64 callbackGasLimit_,
        uint256 seedPrice_,
        uint256 seedDepth_
    ) payable Ownable(msg.sender) {
        if (pair_ == address(0)) revert ZeroAddress();
        if (
            priceDeviationBps_ == 0 || priceDeviationBps_ >= BPS || depthDropBps_ == 0 || depthDropBps_ >= BPS
        ) {
            revert BadThreshold();
        }
        if (callbackGasLimit_ < MIN_CALLBACK_GAS) revert GasLimitTooLow();
        if ((seedPrice_ == 0) != (seedDepth_ == 0)) revert BadSeed();
        originChainId = originChainId_;
        pair = pair_;
        destinationChainId = destinationChainId_;
        watchId = watchId_;
        priceDeviationBps = priceDeviationBps_;
        depthDropBps = depthDropBps_;
        refreshInterval = refreshInterval_;
        retryAfter = retryAfter_;
        callbackGasLimit = callbackGasLimit_;
        if (seedPrice_ != 0) _setBaseline(seedPrice_, seedDepth_);

        SYSTEM.subscribe(
            originChainId_, pair_, SYNC_TOPIC0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
    }

    // ================================================================== react

    /// @inheritdoc IReactive
    /// @dev Never reverts for any log the system contract delivers. Routing: origin Sync -> evaluate;
    ///      vault VaultPaused -> stand down; vault VaultUnpaused -> re-arm; anything else -> ignored.
    function react(LogRecord calldata log_) external onlySystem {
        if (state == State.RETIRED) return;

        if (log_.chainId == originChainId && log_.contractAddress == pair && log_.topic0 == SYNC_TOPIC0) {
            _onSync(log_);
        } else if (vault != address(0) && log_.chainId == destinationChainId && log_.contractAddress == vault)
        {
            if (log_.topic0 == VAULT_PAUSED_TOPIC0 && log_.opCode == 3) {
                _onVaultPaused(log_.topic1, log_.topic2);
            } else if (log_.topic0 == VAULT_UNPAUSED_TOPIC0 && log_.opCode == 3) {
                _onVaultUnpaused(log_.topic2);
            }
        }
    }

    function _onSync(LogRecord calldata log_) internal {
        // Sync(uint112,uint112): LOG1 with exactly two words of data. Anything else is not ours.
        if (log_.opCode != 1 || log_.data.length != 64) return;
        (uint256 r0, uint256 r1) = abi.decode(log_.data, (uint256, uint256));
        if (r0 > type(uint112).max || r1 > type(uint112).max) return;

        uint256 price = r0 == 0 ? 0 : r1 * 1e18 / r0;
        uint256 depth = Math.sqrt(r0 * r1);
        lastPrice = price;
        lastDepth = depth;

        if (!baselined) {
            if (price != 0 && depth != 0) _setBaseline(price, depth);
            emit Observed(price, depth, 0, 0, state);
            return;
        }

        uint256 moveBps = _priceMoveBps(price, refPrice);
        uint256 dropBps = depth >= refDepth ? 0 : (refDepth - depth) * BPS / refDepth;
        emit Observed(price, depth, moveBps, dropBps, state);

        if (state == State.ARMED) {
            uint8 reason = (moveBps > priceDeviationBps ? REASON_PRICE : 0)
                | (dropBps > depthDropBps ? REASON_DEPTH : 0);
            if (reason != 0) {
                epoch += 1;
                state = State.TRIPPED;
                trippedAt = block.timestamp;
                tripPrice = price;
                tripReason = reason;
                retries = 0;
                _requestPause(log_, 0);
            } else if (
                // forge-lint: disable-next-line(block-timestamp)
                block.timestamp >= refUpdatedAt + refreshInterval && price != 0 && depth != 0
            ) {
                _setBaseline(price, depth);
            }
        } else if (state == State.TRIPPED) {
            // Same epoch re-send if the vault has not confirmed yet; the vault's compare-and-set makes a
            // duplicate a no-op. Bounded by MAX_RETRIES.
            // Seconds, not blocks: Base Sepolia makes 5 blocks per second (pitfall).
            // forge-lint: disable-next-line(block-timestamp)
            if (vault != address(0) && retries < MAX_RETRIES && block.timestamp >= trippedAt + retryAfter) {
                retries += 1;
                trippedAt = block.timestamp;
                _requestPause(log_, retries);
            }
        }
        // PAUSED: the vault is already stopped; nothing to do until a human un-pauses it.
    }

    function _onVaultPaused(uint256 watchId_, uint256 epoch_) internal {
        if (epoch_ > epoch) epoch = epoch_;
        state = State.PAUSED;
        emit VaultPauseSeen(watchId_, epoch_);
    }

    function _onVaultUnpaused(uint256 epoch_) internal {
        if (epoch_ > epoch) epoch = epoch_;
        state = State.ARMED;
        retries = 0;
        // A human reviewed and reopened the vault: judge the next events against the market as it is now,
        // not against a reference cached before the incident.
        if (lastPrice != 0 && lastDepth != 0) _setBaseline(lastPrice, lastDepth);
        emit Rearmed(epoch);
    }

    function _requestPause(LogRecord calldata log_, uint8 retry_) internal {
        emit Tripped(epoch, tripReason, tripPrice, log_.blockNumber, log_.txHash, retry_);
        if (vault == address(0)) return; // not wired yet: the trip is recorded, nothing to call.

        bytes memory payload = abi.encodeWithSignature(
            "pause(address,uint256,uint256,uint256,uint8)",
            address(0), // overwritten by Reactive Network with this contract's address
            watchId,
            epoch,
            tripPrice,
            tripReason
        );
        try SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: destinationChainId, recipient: vault, gasLimit: callbackGasLimit, payload: payload
            })
        ) {}
        catch {
            // forge-lint: disable-next-line(reentrancy-events)
            emit CallbackRequestFailed(epoch);
        }
    }

    function _setBaseline(uint256 price_, uint256 depth_) internal {
        baselined = true;
        refPrice = price_;
        refDepth = depth_;
        refUpdatedAt = block.timestamp;
        emit Baseline(price_, depth_);
    }

    function _priceMoveBps(uint256 price_, uint256 ref_) internal pure returns (uint256) {
        if (ref_ == 0) return 0;
        uint256 diff = price_ > ref_ ? price_ - ref_ : ref_ - price_;
        return diff * BPS / ref_;
    }

    // ================================================================== owner

    /// @notice Sets the destination vault once and subscribes to its pause/un-pause events (feedback hop).
    ///         Deploy order: Snapline, then the vault with Snapline's address, then this call.
    /// @param vault_ ProtectedVault address on the destination chain.
    function setVault(address vault_) external onlyOwner {
        if (vault != address(0)) revert VaultAlreadySet();
        if (vault_ == address(0)) revert ZeroAddress();
        if (state == State.RETIRED) revert IsRetired();
        vault = vault_;
        emit VaultSet(vault_);
        SYSTEM.subscribe(
            destinationChainId, vault_, VAULT_PAUSED_TOPIC0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            destinationChainId,
            vault_,
            VAULT_UNPAUSED_TOPIC0,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /// @notice Closes an open trip that the vault never confirmed (for example the vault was in debt), so the
    ///         next threshold crossing opens a new epoch. Does not touch the vault.
    function rearm() external onlyOwner {
        if (state != State.TRIPPED) revert NotTripped();
        state = State.ARMED;
        retries = 0;
        emit Rearmed(epoch);
    }

    /// @notice Retires the watch: removes every subscription so no further reactive transactions happen.
    ///         Also call `retireWatch(watchId)` on the vault so in-flight callbacks become no-ops.
    function retire() external onlyOwner {
        if (state == State.RETIRED) revert IsRetired();
        state = State.RETIRED;
        emit Retired();
        SYSTEM.unsubscribe(
            originChainId, pair, SYNC_TOPIC0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
        );
        if (vault != address(0)) {
            SYSTEM.unsubscribe(
                destinationChainId,
                vault,
                VAULT_PAUSED_TOPIC0,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );
            SYSTEM.unsubscribe(
                destinationChainId,
                vault,
                VAULT_UNPAUSED_TOPIC0,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );
        }
    }

    /// @notice Sends `amount_` of this contract's lREACT to `to_` (owner drains the watch's funding).
    /// @param to_ Recipient.
    /// @param amount_ Amount in wei.
    function withdraw(address payable to_, uint256 amount_) external onlyOwner {
        if (to_ == address(0)) revert ZeroAddress();
        _pay(to_, amount_);
    }

    /// @notice Settles any debt to the system contract from this contract's balance (anyone may call).
    function coverDebt() external {
        _coverDebt();
    }
}
