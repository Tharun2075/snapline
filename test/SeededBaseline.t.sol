// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {Snapline} from "../src/Snapline.sol";
import {ProtectedVault} from "../src/ProtectedVault.sol";
import {SnaplineBase} from "./utils/SnaplineBase.sol";

/// @title SeededBaseline
/// @notice A Snapline seeded at deploy time from the pool's `getReserves()` protects from its first Sync:
///         the first post-deploy manipulation swap trips and pauses the vault. Unseeded (both seeds zero)
///         keeps the v1 behaviour, where the first Sync only sets the reference.
contract SeededBaselineTest is SnaplineBase {
    uint256 internal constant ATTACK_IN = 100e18; // 10 % of reserve0: price falls ~17 %

    /// @dev Fresh Snapline + vault on the same pair, with no Sync delivered yet.
    function _freshWatch(bool seeded_) internal {
        (uint112 r0, uint112 r1,) = pair.getReserves();
        uint256 seedPrice = seeded_ ? uint256(r1) * 1e18 / r0 : 0;
        uint256 seedDepth = seeded_ ? Math.sqrt(uint256(r0) * r1) : 0;
        vm.startPrank(owner);
        snap = new Snapline{value: 1 ether}(
            ORIGIN,
            address(pair),
            DEST,
            WATCH,
            PRICE_BPS,
            DEPTH_BPS,
            REFRESH,
            RETRY,
            CB_GAS,
            seedPrice,
            seedDepth
        );
        vault = new ProtectedVault(IPayable(payable(PROXY)), address(snap), IERC20(address(asset)), WATCH);
        snap.setVault(address(vault));
        vm.stopPrank();
    }

    function test_FirstSyncTripsWhenSeeded() public {
        _freshWatch(true);
        assertTrue(snap.baselined(), "seeded at deploy");
        uint256 before = sys.callbackCount();

        _swapAndReact(attacker, true, ATTACK_IN); // the first Sync this watch ever sees
        assertEq(uint256(snap.state()), uint256(Snapline.State.TRIPPED), "first Sync trips");
        assertEq(sys.callbackCount(), before + 1, "one pause request");

        _relayAndFeedback(before);
        assertTrue(vault.paused(), "vault paused");
        assertEq(uint256(snap.state()), uint256(Snapline.State.PAUSED), "feedback seen");
    }

    function test_FirstSyncOnlyBaselinesWhenUnseeded() public {
        _freshWatch(false);
        assertFalse(snap.baselined());
        uint256 before = sys.callbackCount();

        _swapAndReact(attacker, true, ATTACK_IN);
        assertEq(uint256(snap.state()), uint256(Snapline.State.ARMED), "v1 behaviour: no trip");
        assertEq(sys.callbackCount(), before, "no pause request");
        assertTrue(snap.baselined());
    }

    function test_ConstructorRejectsHalfSeed() public {
        vm.expectRevert(Snapline.BadSeed.selector);
        new Snapline(
            ORIGIN, address(pair), DEST, WATCH, PRICE_BPS, DEPTH_BPS, REFRESH, RETRY, CB_GAS, 1e18, 0
        );
        vm.expectRevert(Snapline.BadSeed.selector);
        new Snapline(
            ORIGIN, address(pair), DEST, WATCH, PRICE_BPS, DEPTH_BPS, REFRESH, RETRY, CB_GAS, 0, 1e18
        );
    }
}
