// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Vm} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {AbstractPayer} from "@reactive/src/base/AbstractPayer.sol";
import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {Snapline} from "../src/Snapline.sol";
import {LendingVault, IReservesPair} from "../src/LendingVault.sol";
import {SnaplineBase} from "./utils/SnaplineBase.sol";

/// @notice Lending-market drain: a vault that prices collateral from the spot reserves of the pair Snapline
///         watches. Pool, vaults and Snapline's origin and destination are all one chain (Unichain Sepolia).
contract LendingVaultTest is SnaplineBase {
    uint256 internal constant LTV = 7500; // 75 %
    uint256 internal constant COLL = 100e18; // attacker collateral, worth 200k tUSD at the seed price 2000
    uint256 internal constant LIQ = 1_000_000e18; // lender liquidity in each vault
    uint256 internal constant PUMP = 1_000_000e18; // tUSD swapped in: price 2000 -> ~4500
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    Snapline internal lsnap; // origin = destination = DEST
    LendingVault internal prot;
    LendingVault internal ctrl;
    uint256 private _tx = 1_000_000;

    function setUp() public override {
        super.setUp();
        vm.startPrank(owner);
        lsnap = new Snapline{value: 1 ether}(
            DEST, address(pair), DEST, WATCH, PRICE_BPS, DEPTH_BPS, REFRESH, RETRY, CB_GAS, 0, 0
        );
        prot = new LendingVault(IPayable(payable(PROXY)), address(lsnap), IReservesPair(address(pair)), LTV, WATCH);
        ctrl = new LendingVault(IPayable(payable(PROXY)), DEAD, IReservesPair(address(pair)), LTV, WATCH);
        lsnap.setVault(address(prot));
        t1.mint(owner, 2 * LIQ);
        t1.approve(address(prot), LIQ);
        t1.approve(address(ctrl), LIQ);
        prot.supply(LIQ);
        ctrl.supply(LIQ);
        vm.stopPrank();

        _lreact(address(pair), snap.SYNC_TOPIC0(), 0, abi.encode(SEED0, SEED1), 1); // baseline
        _deposit(address(prot));
        _deposit(address(ctrl));
    }

    // ------------------------------------------------------------ helpers

    function _deposit(address v_) internal {
        t0.mint(attacker, COLL);
        vm.startPrank(attacker);
        t0.approve(v_, COLL);
        LendingVault(payable(v_)).depositCollateral(COLL);
        vm.stopPrank();
    }

    function _lreact(address emitter_, uint256 topic0_, uint256 topic1_, bytes memory data_, uint256 opCode_)
        internal
    {
        IReactive.LogRecord memory r;
        r.chainId = DEST;
        r.contractAddress = emitter_;
        r.topic0 = topic0_;
        r.topic1 = topic1_;
        r.data = data_;
        r.opCode = opCode_;
        r.blockNumber = block.number;
        r.txHash = _tx++;
        vm.prank(SYSTEM);
        lsnap.react(r);
    }

    /// @dev The attacker's manipulation swap, with its Sync delivered to the same-chain Snapline.
    function _pump() internal {
        t1.mint(attacker, PUMP);
        vm.startPrank(attacker);
        t1.approve(address(pair), PUMP);
        pair.swapExactIn(false, PUMP, attacker);
        vm.stopPrank();
        (uint112 r0, uint112 r1,) = pair.getReserves();
        _lreact(address(pair), snap.SYNC_TOPIC0(), 0, abi.encode(uint256(r0), uint256(r1)), 1);
    }

    /// @dev Relay Snapline's latest callback through the proxy, as Reactive Network would.
    function _relayLast() internal returns (bool) {
        uint256 i = sys.callbackCount() - 1;
        ISystemContract.CallbackConfiguration_V_1_0 memory cfg = sys.callbackAt(i);
        bytes memory payload = cfg.payload;
        address sender = sys.callbackSenders(i);
        assembly {
            mstore(add(payload, 36), sender)
        }
        assertEq(cfg.recipient, address(prot));
        assertEq(cfg.chainId, DEST);
        vm.prank(PROXY);
        (bool ok,) = cfg.recipient.call{gas: cfg.gasLimit}(payload);
        return ok;
    }

    // ------------------------------------------------------------ market basics

    function test_L01_BorrowUpToLtvOfSpotValue() public {
        assertEq(prot.spotPrice(), 2000e18);
        assertEq(prot.available(attacker), 150_000e18); // 100 * 2000 * 75 %
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(LendingVault.ExceedsLimit.selector, 150_001e18, 150_000e18));
        prot.borrow(150_001e18);
        vm.prank(attacker);
        prot.borrow(150_000e18);
        assertEq(t1.balanceOf(attacker), 150_000e18);
        assertEq(prot.available(attacker), 0);
    }

    function test_L02_ControlOverBorrowsAfterManipulationSwap() public {
        uint256 fair = COLL * 2000; // collateral value at the pre-attack price, in tUSD wei
        _pump();
        uint256 spot = ctrl.spotPrice();
        assertGt(spot, 4000e18, "swap pumped the spot price");
        uint256 avail = ctrl.available(attacker);
        vm.prank(attacker);
        ctrl.borrow(avail);
        assertFalse(ctrl.paused(), "nothing can pause the control");
        // Debt now exceeds what the collateral is really worth: the lender holds bad debt.
        assertGt(ctrl.debtOf(attacker), fair);
        assertGt(ctrl.debtOf(attacker) - fair, 60_000e18);
    }

    // ------------------------------------------------------------ Snapline stops the over-borrow

    function test_L03_SameChainSnaplinePausesAndBorrowIsBlocked() public {
        uint256 before = sys.callbackCount();
        _pump();
        assertEq(uint8(lsnap.state()), uint8(Snapline.State.TRIPPED));
        assertEq(sys.callbackCount(), before + 1, "one pause callback");

        vm.recordLogs();
        assertTrue(_relayLast(), "callback accepted");
        assertTrue(prot.paused());
        // Feedback: the vault's VaultPaused (same chain) moves Snapline to PAUSED.
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (uint256(logs[i].topics[0]) == lsnap.VAULT_PAUSED_TOPIC0()) {
                IReactive.LogRecord memory r;
                r.chainId = DEST;
                r.contractAddress = address(prot);
                r.topic0 = uint256(logs[i].topics[0]);
                r.topic1 = uint256(logs[i].topics[1]);
                r.topic2 = uint256(logs[i].topics[2]);
                r.data = logs[i].data;
                r.opCode = 3;
                vm.prank(SYSTEM);
                lsnap.react(r);
            }
        }
        assertEq(uint8(lsnap.state()), uint8(Snapline.State.PAUSED));

        vm.prank(attacker);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        prot.borrow(1e18);
        assertEq(prot.debtOf(attacker), 0, "protected vault lent nothing");

        // Same swap, same attacker, unprotected copy: the over-borrow goes through.
        uint256 avail = ctrl.available(attacker);
        vm.prank(attacker);
        ctrl.borrow(avail);
        assertGt(ctrl.debtOf(attacker), COLL * 2000);
    }

    function test_L04_DepositAlsoBlockedRepayOpenWhilePaused() public {
        vm.prank(attacker);
        prot.borrow(10_000e18);
        vm.prank(owner);
        prot.ownerPause();
        vm.prank(attacker);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        prot.depositCollateral(1);
        vm.startPrank(attacker);
        t1.approve(address(prot), 10_000e18);
        prot.repay(10_000e18);
        vm.stopPrank();
        assertEq(prot.debtOf(attacker), 0);
    }

    // ------------------------------------------------------------ auth (copied from ProtectedVault)

    function testFuzz_L05_DirectPauseReverts(address caller_) public {
        vm.assume(caller_ != PROXY);
        vm.prank(caller_);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, caller_, PROXY));
        prot.pause(address(lsnap), WATCH, 1, 1, 1);
        assertFalse(prot.paused());
    }

    function testFuzz_L06_ForeignReactiveContractReverts(address rvm_) public {
        vm.assume(rvm_ != address(lsnap));
        vm.prank(PROXY);
        vm.expectRevert(
            abi.encodeWithSelector(AbstractCallback.CallbackNotAuthorized.selector, rvm_, address(lsnap))
        );
        prot.pause(rvm_, WATCH, 1, 1, 1);
        assertFalse(prot.paused());
    }

    function test_L07_ControlRejectsSnapline() public {
        vm.prank(PROXY);
        vm.expectRevert(abi.encodeWithSelector(AbstractCallback.CallbackNotAuthorized.selector, address(lsnap), DEAD));
        ctrl.pause(address(lsnap), WATCH, 1, 1, 1);
    }

    function test_L08_StrangersCannotUseHumanControls() public {
        vm.startPrank(attacker);
        bytes memory err = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, attacker);
        vm.expectRevert(err);
        prot.ownerPause();
        vm.expectRevert(err);
        prot.unpause();
        vm.expectRevert(err);
        prot.writeOff(attacker);
        vm.expectRevert(err);
        prot.retireWatch(WATCH);
        vm.stopPrank();
    }

    function test_L09_DuplicatePauseIsConflictNotRevert() public {
        vm.startPrank(PROXY);
        assertTrue(prot.pause(address(lsnap), WATCH, 1, 4500e18, 1));
        assertFalse(prot.pause(address(lsnap), WATCH, 1, 4500e18, 1));
        vm.stopPrank();
        assertEq(prot.lastEpoch(), 1);
    }

    function test_L10_WriteOffBooksBadDebt() public {
        _pump();
        uint256 avail = ctrl.available(attacker);
        vm.prank(attacker);
        ctrl.borrow(avail);
        vm.prank(owner);
        ctrl.writeOff(attacker);
        assertEq(ctrl.totalWrittenOff(), avail);
        assertEq(ctrl.debtOf(attacker), 0);
        assertEq(ctrl.collateralOf(attacker), 0);
        assertEq(t0.balanceOf(owner), COLL, "collateral seized");
    }
}
