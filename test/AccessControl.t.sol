// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {AbstractPayer} from "@reactive/src/base/AbstractPayer.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {Tripwire} from "../src/Tripwire.sol";
import {ProtectedVault} from "../src/ProtectedVault.sol";
import {TripwireBase} from "./utils/TripwireBase.sol";

/// @title AccessControl
/// @notice TEST PLAN T10 (spoofed callers cannot pause) and T15 (human controls), plus wiring checks.
contract AccessControlTest is TripwireBase {
    // ------------------------------------------------------------------ T10

    /// @notice A direct call from anyone but the callback proxy reverts, whatever sender it claims.
    function testFuzz_T10_DirectCallReverts(address caller_, uint256 epoch_) public {
        vm.assume(caller_ != PROXY);
        vm.prank(caller_);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, caller_, PROXY));
        vault.pause(address(tw), WATCH, epoch_, 1, 1);
        assertFalse(vault.paused());
    }

    /// @notice Through the real proxy, but requested by another reactive contract: reverts.
    function testFuzz_T10_ForeignReactiveContractReverts(address rvm_) public {
        vm.assume(rvm_ != address(tw));
        vm.prank(PROXY);
        vm.expectRevert(
            abi.encodeWithSelector(AbstractCallback.CallbackNotAuthorized.selector, rvm_, address(tw))
        );
        vault.pause(rvm_, WATCH, 1, 1, 1);
        assertFalse(vault.paused());
    }

    /// @notice The legitimate path (proxy + Tripwire's injected address) succeeds.
    function test_T10_ProxyPathSucceeds() public {
        vm.prank(PROXY);
        assertTrue(vault.pause(address(tw), WATCH, 1, 2000e18, 1));
        assertTrue(vault.paused());
    }

    // ------------------------------------------------------------------ T15

    function test_T15_OwnerPauseUnpause() public {
        vm.startPrank(owner);
        vault.ownerPause();
        assertTrue(vault.paused());
        vault.unpause();
        assertFalse(vault.paused());
        vm.stopPrank();
    }

    function test_T15_StrangersCannotUseHumanControls() public {
        bytes memory unauthorized =
            abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker);
        vm.startPrank(attacker);
        vm.expectRevert(unauthorized);
        vault.ownerPause();
        vm.expectRevert(unauthorized);
        vault.unpause();
        vm.expectRevert(unauthorized);
        vault.retireWatch(WATCH);
        vm.expectRevert(unauthorized);
        tw.retire();
        vm.expectRevert(unauthorized);
        tw.withdraw(payable(attacker), 1);
        vm.expectRevert(unauthorized);
        tw.setVault(attacker);
        vm.expectRevert(unauthorized);
        tw.rearm();
        vm.stopPrank();
    }

    function test_T15_OwnerWithdrawsFunding() public {
        uint256 bal = address(tw).balance;
        assertEq(bal, 1 ether, "funded by payable constructor");
        address payable to = payable(makeAddr("treasury"));
        vm.prank(owner);
        tw.withdraw(to, bal);
        assertEq(to.balance, bal);
        assertEq(address(tw).balance, 0);
    }

    function test_T15_RetireRemovesSubscriptions() public {
        vm.prank(owner);
        tw.retire();
        assertEq(sys.activeSubscriptions(address(tw)), 0);
        vm.prank(owner);
        vm.expectRevert(Tripwire.IsRetired.selector);
        tw.retire();
    }

    // ------------------------------------------------------------------ wiring

    function test_SubscriptionsCoverPoolAndFeedback() public view {
        assertTrue(sys.isSubscribed(address(tw), ORIGIN, address(pair), tw.SYNC_TOPIC0()));
        assertTrue(sys.isSubscribed(address(tw), DEST, address(vault), tw.VAULT_PAUSED_TOPIC0()));
        assertTrue(sys.isSubscribed(address(tw), DEST, address(vault), tw.VAULT_UNPAUSED_TOPIC0()));
    }

    function test_TopicsMatchEmittedEvents() public view {
        // Uniswap V2 Sync topic, as seen on mainnet pairs.
        assertEq(tw.SYNC_TOPIC0(), 0x1c411e9a96e071241c2f21f7726b17ae89e3cab4c78be50e062b03a9fffbbad1);
        assertEq(tw.VAULT_PAUSED_TOPIC0(), uint256(ProtectedVault.VaultPaused.selector));
        assertEq(tw.VAULT_UNPAUSED_TOPIC0(), uint256(ProtectedVault.VaultUnpaused.selector));
        assertEq(
            uint256(ProtectedVault.VaultPaused.selector),
            uint256(keccak256("VaultPaused(uint256,uint256,uint256,uint8)"))
        );
        assertEq(
            uint256(ProtectedVault.VaultUnpaused.selector),
            uint256(keccak256("VaultUnpaused(address,uint256)"))
        );
    }

    function test_SetVaultOnlyOnce() public {
        vm.prank(owner);
        vm.expectRevert(Tripwire.VaultAlreadySet.selector);
        tw.setVault(address(1));
    }

    function test_ConstructorRejectsLowGasAndBadThresholds() public {
        vm.expectRevert(Tripwire.GasLimitTooLow.selector);
        new Tripwire(ORIGIN, address(pair), DEST, WATCH, PRICE_BPS, DEPTH_BPS, REFRESH, RETRY, 99_999);
        vm.expectRevert(Tripwire.BadThreshold.selector);
        new Tripwire(ORIGIN, address(pair), DEST, WATCH, 0, DEPTH_BPS, REFRESH, RETRY, CB_GAS);
        vm.expectRevert(Tripwire.BadThreshold.selector);
        new Tripwire(ORIGIN, address(pair), DEST, WATCH, PRICE_BPS, 10_000, REFRESH, RETRY, CB_GAS);
        vm.expectRevert(Tripwire.ZeroAddress.selector);
        new Tripwire(ORIGIN, address(0), DEST, WATCH, PRICE_BPS, DEPTH_BPS, REFRESH, RETRY, CB_GAS);
    }

    function test_CallbackPayloadReservesSenderSlot() public {
        _reactSync(SEED0 * 2, SEED1);
        bytes memory payload = sys.callbackAt(0).payload;
        bytes4 sel;
        address first;
        assembly {
            sel := mload(add(payload, 32))
            first := mload(add(payload, 36))
        }
        assertEq(sel, ProtectedVault.pause.selector);
        assertEq(first, address(0), "first argument left for Reactive Network");
    }
}
