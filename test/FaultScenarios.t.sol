// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Vm} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Snapline} from "../src/Snapline.sol";
import {ProtectedVault} from "../src/ProtectedVault.sol";
import {SnaplineBase} from "./utils/SnaplineBase.sol";

/// @title FaultScenarios
/// @notice TEST PLAN T6 (a)-(f): compare-and-set pause, human-only un-pause, feedback hop, retirement.
contract FaultScenariosTest is SnaplineBase {
    uint256 internal constant ATTACK_IN = 100e18; // 10 % of reserve0: price falls ~17 %

    function _tripByAttack() internal {
        _swapAndReact(attacker, true, ATTACK_IN);
        assertEq(uint256(snap.state()), uint256(Snapline.State.TRIPPED), "should trip");
        assertEq(sys.callbackCount(), 1, "one pause request");
    }

    // ------------------------------------------------------------------ baseline behaviour

    function test_SmallSwapDoesNotTrip() public {
        _swapAndReact(user, true, 1e18); // ~0.2 % move
        assertEq(uint256(snap.state()), uint256(Snapline.State.ARMED));
        assertEq(sys.callbackCount(), 0);
    }

    function test_FullLoop_AttackPausesVault() public {
        _tripByAttack();
        (uint256 watchId, uint256 epoch, uint256 price, uint8 reason) = _decodePause(0);
        assertEq(watchId, WATCH);
        assertEq(epoch, 1);
        assertEq(reason, 1, "price trigger");
        assertEq(price, snap.lastPrice());
        assertGe(sys.callbackAt(0).gasLimit, snap.MIN_CALLBACK_GAS());
        assertEq(sys.callbackAt(0).chainId, DEST);
        assertEq(sys.callbackAt(0).recipient, address(vault));

        _relayAndFeedback(0);
        assertTrue(vault.paused());
        assertEq(vault.lastEpoch(), 1);
        assertEq(uint256(snap.state()), uint256(Snapline.State.PAUSED), "feedback seen");

        // Deposits and withdrawals are frozen while paused.
        asset.mint(user, 1e18);
        vm.startPrank(user);
        asset.approve(address(vault), 1e18);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.deposit(1e18);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ T6a

    /// @notice (a) Later good write on the same record: price comes back next block; the vault stays paused
    ///         and only the owner's unpause() clears it.
    function test_T6a_PriceRecoveryDoesNotUnpause() public {
        uint256 before = t1.balanceOf(attacker);
        _tripByAttack();
        _relayAndFeedback(0);
        uint256 got = t1.balanceOf(attacker) - before;

        vm.roll(block.number + 1);
        vm.warp(vm.getBlockTimestamp() + 1);
        _swapAndReact(attacker, false, got); // swap back: price returns inside the band
        uint256 p = snap.lastPrice();
        uint256 ref = snap.refPrice();
        assertLt((p > ref ? p - ref : ref - p) * 10_000 / ref, PRICE_BPS, "price back inside the band");

        assertTrue(vault.paused(), "still paused");
        assertEq(sys.callbackCount(), 1, "no new callback, and no un-pause path exists");

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker));
        vault.unpause();

        _ownerVaultCallAndFeedback(abi.encodeCall(ProtectedVault.unpause, ()));
        assertFalse(vault.paused());
        assertEq(uint256(snap.state()), uint256(Snapline.State.ARMED), "re-armed only after human un-pause");
    }

    // ------------------------------------------------------------------ T6b

    /// @notice (b) Two fields of one row: one Sync drops both reserves 60 %; price unchanged, depth trigger fires.
    function test_T6b_DepthDropFromOneEvent() public {
        vm.recordLogs();
        vm.prank(owner);
        pair.removeLiquidity(6000, owner);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 syncs;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(pair) && uint256(logs[i].topics[0]) == snap.SYNC_TOPIC0()) {
                ++syncs;
            }
        }
        assertEq(syncs, 1, "exactly one Sync event");
        _deliver(logs, address(pair), ORIGIN);

        assertEq(sys.callbackCount(), 1);
        (,,, uint8 reason) = _decodePause(0);
        assertEq(reason, 2, "depth only, not price");
        assertEq(snap.lastPrice(), snap.refPrice(), "price unchanged (post-event reserves)");
        assertEq(snap.lastDepth(), snap.refDepth() * 4 / 10, "depth from post-event reserves");
    }

    function test_T6b_BothTriggersFromOneEvent() public {
        _reactSync(SEED0 / 4, SEED1 / 8); // depth -75 %, price -50 %
        (,,, uint8 reason) = _decodePause(0);
        assertEq(reason, 3);
    }

    // ------------------------------------------------------------------ T6c

    /// @notice (c) Two-hop dependency: after VaultPaused is seen, further origin events in that epoch
    ///         produce no callback; before it is seen, a duplicate is a no-op on the vault.
    function test_T6c_DuplicateBeforeFeedbackIsNoOp() public {
        _tripByAttack();
        // Feedback not yet seen; time passes; another attack event arrives -> same-epoch re-send.
        vm.warp(vm.getBlockTimestamp() + RETRY);
        _swapAndReact(attacker, true, ATTACK_IN);
        assertEq(sys.callbackCount(), 2, "one re-send");
        (, uint256 e0,,) = _decodePause(0);
        (, uint256 e1,,) = _decodePause(1);
        assertEq(e0, e1, "same epoch");

        Vm.Log[] memory first = _relay(0);
        Vm.Log[] memory second = _relay(1);
        assertEq(_countConflicts(first), 0);
        assertEq(_countConflicts(second), 1, "duplicate rejected");
        assertEq(vault.lastEpoch(), 1);
        assertTrue(vault.paused());
    }

    function test_T6c_NoCallbackAfterFeedback() public {
        _tripByAttack();
        _relayAndFeedback(0);
        for (uint256 i; i < 5; ++i) {
            vm.warp(vm.getBlockTimestamp() + RETRY + 1);
            _swapAndReact(attacker, true, ATTACK_IN);
        }
        assertEq(sys.callbackCount(), 1, "epoch closed by feedback");
        assertEq(snap.epoch(), 1);
    }

    function test_T6c_RetriesAreBounded() public {
        _tripByAttack();
        for (uint256 i; i < 10; ++i) {
            vm.warp(vm.getBlockTimestamp() + RETRY);
            _reactSync(SEED0 * 2, SEED1);
        }
        assertEq(sys.callbackCount(), 1 + snap.MAX_RETRIES());
    }

    // ------------------------------------------------------------------ T6d

    /// @notice (d) Two bad actors in the same origin block: exactly one vault state change.
    function test_T6d_TwoAttackersSameBlock() public {
        _swapAndReact(attacker, true, ATTACK_IN);
        _swapAndReact(attacker2, true, ATTACK_IN); // same block, same timestamp
        assertEq(sys.callbackCount(), 1, "one trip per epoch");
        _relay(0);
        assertTrue(vault.paused());
        assertEq(vault.lastEpoch(), 1);
    }

    function test_T6d_TwoCallbacksSameEpochOneChange() public {
        vm.prank(PROXY);
        assertTrue(vault.pause(address(snap), WATCH, 7, 1, 1));
        vm.recordLogs();
        vm.prank(PROXY);
        assertFalse(vault.pause(address(snap), WATCH, 7, 2, 1));
        assertEq(_countConflicts(vm.getRecordedLogs()), 1);
        assertEq(vault.lastEpoch(), 7);
    }

    function test_T6d_StaleEpochAfterUnpauseIsNoOp() public {
        vm.prank(PROXY);
        vault.pause(address(snap), WATCH, 5, 1, 1);
        vm.prank(owner);
        vault.unpause();
        vm.prank(PROXY);
        assertFalse(vault.pause(address(snap), WATCH, 5, 1, 1), "replayed epoch");
        vm.prank(PROXY);
        assertFalse(vault.pause(address(snap), WATCH, 4, 1, 1), "older epoch");
        assertFalse(vault.paused());
    }

    // ------------------------------------------------------------------ T6e

    /// @notice (e) Delete with cascade: retire the watch on both sides; the in-flight callback is rejected
    ///         and Snapline holds no subscriptions afterwards.
    function test_T6e_RetireCascade() public {
        assertEq(sys.activeSubscriptions(address(snap)), 3);
        _tripByAttack(); // callback 0 is in flight

        vm.startPrank(owner);
        snap.retire();
        vault.retireWatch(WATCH);
        vm.stopPrank();
        assertEq(sys.activeSubscriptions(address(snap)), 0, "no subscriptions -> no react txs");

        Vm.Log[] memory logs = _relay(0);
        assertEq(_countConflicts(logs), 1, "in-flight callback rejected");
        assertFalse(vault.paused());

        // A straggler event delivered anyway changes nothing.
        _swapAndReact(attacker, true, ATTACK_IN);
        assertEq(sys.callbackCount(), 1);
        assertEq(uint256(snap.state()), uint256(Snapline.State.RETIRED));
    }

    // ------------------------------------------------------------------ T6f

    /// @notice (f) Edit from outside the system: the owner pauses/unpauses directly. Snapline never overwrites
    ///         that state, the next deviation opens a new epoch, and a pause on a paused vault is a no-op.
    function test_T6f_OutsideEdits() public {
        _ownerVaultCallAndFeedback(abi.encodeCall(ProtectedVault.ownerPause, ()));
        assertEq(uint256(snap.state()), uint256(Snapline.State.PAUSED), "manual pause respected");

        _swapAndReact(attacker, true, ATTACK_IN);
        assertEq(sys.callbackCount(), 0, "no callback while manually paused");

        _ownerVaultCallAndFeedback(abi.encodeCall(ProtectedVault.unpause, ()));
        assertEq(uint256(snap.state()), uint256(Snapline.State.ARMED));
        assertEq(snap.refPrice(), snap.lastPrice(), "re-baselined on current reserves, not cached ones");

        // Next deviation: new epoch.
        _swapAndReact(attacker, true, ATTACK_IN);
        assertEq(sys.callbackCount(), 1);
        (, uint256 epoch,,) = _decodePause(0);
        assertEq(epoch, 1);

        // Owner pauses by hand before the callback lands: the callback is a no-op.
        vm.prank(owner);
        vault.ownerPause();
        Vm.Log[] memory logs = _relay(0);
        assertEq(_countConflicts(logs), 1);
        assertEq(vault.lastEpoch(), 0, "manual state kept");
    }

    function test_T6f_EpochFollowsVault() public {
        // The vault's lastEpoch is ahead (e.g. an older Snapline deployment); Snapline adopts it.
        vm.prank(PROXY);
        vault.pause(address(snap), WATCH, 9, 1, 1);
        _ownerVaultCallAndFeedback(abi.encodeCall(ProtectedVault.unpause, ()));
        assertEq(snap.epoch(), 9);
        _swapAndReact(attacker, true, ATTACK_IN);
        (, uint256 epoch,,) = _decodePause(0);
        assertEq(epoch, 10);
        _relay(0);
        assertTrue(vault.paused());
    }

    // ------------------------------------------------------------------ owner paths on Snapline

    function test_RearmAfterUnconfirmedTrip() public {
        _tripByAttack();
        vm.prank(owner);
        snap.rearm();
        assertEq(uint256(snap.state()), uint256(Snapline.State.ARMED));
        _reactSync(SEED0 * 2, SEED1);
        (, uint256 epoch,,) = _decodePause(1);
        assertEq(epoch, 2, "new epoch");
    }

    function test_ReferenceRefreshUsesSeconds() public {
        // Slow drift of 3 % per step is followed when steps are at least REFRESH seconds apart.
        uint256 r1 = SEED1;
        for (uint256 i; i < 5; ++i) {
            vm.warp(vm.getBlockTimestamp() + REFRESH);
            r1 = r1 * 103 / 100;
            _reactSync(SEED0, r1);
        }
        assertEq(sys.callbackCount(), 0, "drift followed");
        // The same drift packed into one minute is caught.
        uint256 r1b = r1;
        for (uint256 i; i < 3; ++i) {
            r1b = r1b * 103 / 100;
            _reactSync(SEED0, r1b);
        }
        assertEq(sys.callbackCount(), 1, "fast step-wise move caught");
    }

    function test_CallbackRequestFailureKeepsTripOpen() public {
        sys.setFailCallbacks(true);
        _swapAndReact(attacker, true, ATTACK_IN); // must not revert
        assertEq(uint256(snap.state()), uint256(Snapline.State.TRIPPED));
        sys.setFailCallbacks(false);
        vm.warp(vm.getBlockTimestamp() + RETRY);
        _reactSync(SEED0 * 2, SEED1);
        assertEq(sys.callbackCount(), 1, "retry delivered");
    }
}
