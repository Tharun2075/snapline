// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {AbstractPayer} from "@reactive/src/base/AbstractPayer.sol";
import {Snapline} from "../src/Snapline.sol";
import {SnaplineBase} from "./utils/SnaplineBase.sol";

/// @title NoRevertFuzz
/// @notice TEST PLAN T8: `react()` never reverts for any log the system contract can deliver
///         (reverts in react() are billed in full on Reactive Network).
contract NoRevertFuzzTest is SnaplineBase {
    /// @notice Fully random LogRecord.
    function testFuzz_T8_RandomLogNeverReverts(IReactive.LogRecord memory log_) public {
        _react(log_);
    }

    /// @notice Random payloads on the exact Sync route (wrong lengths, dirty high bits, zero reserves).
    function testFuzz_T8_RandomSyncDataNeverReverts(bytes memory data_, uint8 opCode_, bool failCallbacks_)
        public
    {
        sys.setFailCallbacks(failCallbacks_);
        IReactive.LogRecord memory log_ = _syncLog(0, 0);
        log_.data = data_;
        log_.opCode = opCode_ % 5;
        _react(log_);
    }

    /// @notice Random reserves, including 0 and type(uint256).max words.
    function testFuzz_T8_RandomReservesNeverRevert(uint256 r0_, uint256 r1_, bool failCallbacks_) public {
        sys.setFailCallbacks(failCallbacks_);
        _reactSync(r0_, r1_);
        _reactSync(r1_, r0_);
    }

    /// @notice Random topics on the vault feedback route.
    function testFuzz_T8_RandomVaultEventsNeverRevert(
        uint256 topic0Pick_,
        uint256 t1_,
        uint256 t2_,
        bytes memory d_
    ) public {
        uint256[3] memory sigs = [snap.VAULT_PAUSED_TOPIC0(), snap.VAULT_UNPAUSED_TOPIC0(), topic0Pick_];
        IReactive.LogRecord memory log_;
        log_.chainId = DEST;
        log_.contractAddress = address(vault);
        log_.topic0 = sigs[topic0Pick_ % 3];
        log_.topic1 = t1_;
        log_.topic2 = t2_;
        log_.data = d_;
        log_.opCode = 3;
        _react(log_);
    }

    /// @notice Random sequences of reserves and time steps: never reverts, and per epoch at most
    ///         1 + MAX_RETRIES requests, with epochs never going backwards.
    function testFuzz_T8_SequencesNeverRevertAndStayBounded(
        uint112[12] memory r0s_,
        uint112[12] memory r1s_,
        uint8[12] memory dts_
    ) public {
        for (uint256 i; i < 12; ++i) {
            vm.warp(vm.getBlockTimestamp() + dts_[i]);
            _reactSync(r0s_[i], r1s_[i]);
        }
        uint256 n = sys.callbackCount();
        uint256 lastEpoch;
        uint256 perEpoch;
        for (uint256 i; i < n; ++i) {
            (, uint256 e,,) = _decodePause(i);
            assertGe(e, lastEpoch, "epochs never go backwards");
            perEpoch = e == lastEpoch ? perEpoch + 1 : 1;
            assertLe(perEpoch, 1 + snap.MAX_RETRIES());
            lastEpoch = e;
            assertGe(sys.callbackAt(i).gasLimit, snap.MIN_CALLBACK_GAS());
        }
    }

    /// @notice Random logs in every lifecycle state.
    function testFuzz_T8_AllStates(uint8 stateSeed_, IReactive.LogRecord memory log_) public {
        uint8 s = stateSeed_ % 4;
        if (s >= 1) _reactSync(SEED0 * 2, SEED1); // TRIPPED
        if (s >= 2) _relayAndFeedback(0); // PAUSED
        if (s == 3) {
            vm.prank(owner);
            snap.retire(); // RETIRED
        }
        _react(log_);
    }

    /// @notice Only the system contract may call react() (that revert is the intended auth check).
    function testFuzz_ReactOnlySystem(address caller_) public {
        vm.assume(caller_ != SYSTEM);
        IReactive.LogRecord memory log_ = _syncLog(1, 1);
        vm.prank(caller_);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, caller_, SYSTEM));
        snap.react(log_);
        assertEq(uint256(snap.state()), uint256(Snapline.State.ARMED));
    }
}
