// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {Snapline} from "../src/Snapline.sol";
import {IReservesPair} from "../src/LendingVault.sol";
import {RateLimitedLendingVault} from "../src/RateLimitedLendingVault.sol";
import {SnaplineBase} from "./utils/SnaplineBase.sol";

/// @notice Worst-case attacker against the spot-priced lending market: no pacing, the largest borrow the vault
///         allows in the swap's own block and in every block after it. The per-block cap bounds what leaves the
///         protected vault before Snapline's pause lands; the control (no Snapline) is drained to its limit.
contract RateLimitedLendingVaultTest is SnaplineBase {
    uint256 internal constant LTV = 7500;
    uint256 internal constant COLL = 100e18; // worth 200k at the fair price 2000
    uint256 internal constant FAIR = 200_000e18; // COLL * P0
    uint256 internal constant LIQ = 1_000_000e18;
    uint256 internal constant PUMP = 1_000_000e18; // price 2000 -> ~4500
    uint256 internal constant CAP = 50_000e18; // per-block borrow cap of both vaults
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    Snapline internal lsnap;
    RateLimitedLendingVault internal prot;
    RateLimitedLendingVault internal ctrl;
    uint256 private _tx = 2_000_000;
    address internal bob = makeAddr("bob");

    function setUp() public override {
        super.setUp();
        vm.startPrank(owner);
        lsnap = new Snapline{value: 1 ether}(
            DEST, address(pair), DEST, WATCH, PRICE_BPS, DEPTH_BPS, REFRESH, RETRY, CB_GAS, 0, 0
        );
        prot = new RateLimitedLendingVault(
            IPayable(payable(PROXY)), address(lsnap), IReservesPair(address(pair)), LTV, WATCH, CAP
        );
        ctrl = new RateLimitedLendingVault(IPayable(payable(PROXY)), DEAD, IReservesPair(address(pair)), LTV, WATCH, CAP);
        lsnap.setVault(address(prot));
        t1.mint(owner, 2 * LIQ);
        t1.approve(address(prot), LIQ);
        t1.approve(address(ctrl), LIQ);
        prot.supply(LIQ);
        ctrl.supply(LIQ);
        vm.stopPrank();

        _lreact(address(pair), snap.SYNC_TOPIC0(), 0, abi.encode(SEED0, SEED1), 1); // baseline
        _deposit(address(prot), attacker);
        _deposit(address(ctrl), attacker);
    }

    // ------------------------------------------------------------ helpers

    function _deposit(address v_, address who_) internal {
        t0.mint(who_, COLL);
        vm.startPrank(who_);
        t0.approve(v_, COLL);
        RateLimitedLendingVault(payable(v_)).depositCollateral(COLL);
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

    function _pump() internal {
        t1.mint(attacker, PUMP);
        vm.startPrank(attacker);
        t1.approve(address(pair), PUMP);
        pair.swapExactIn(false, PUMP, attacker);
        vm.stopPrank();
        (uint112 r0, uint112 r1,) = pair.getReserves();
        _lreact(address(pair), snap.SYNC_TOPIC0(), 0, abi.encode(uint256(r0), uint256(r1)), 1);
    }

    function _relayLast() internal returns (bool) {
        uint256 i = sys.callbackCount() - 1;
        ISystemContract.CallbackConfiguration_V_1_0 memory cfg = sys.callbackAt(i);
        bytes memory payload = cfg.payload;
        address sender = sys.callbackSenders(i);
        assembly {
            mstore(add(payload, 36), sender)
        }
        assertEq(cfg.recipient, address(prot));
        vm.prank(PROXY);
        (bool ok,) = cfg.recipient.call{gas: cfg.gasLimit}(payload);
        return ok;
    }

    /// @dev One block of the worst-case attacker: borrowMax on the vault if it is not paused.
    function _maxBorrow(RateLimitedLendingVault v_) internal {
        if (v_.paused()) return;
        if (v_.available(attacker) == 0 || v_.blockRoom() == 0) return;
        vm.prank(attacker);
        v_.borrowMax();
    }

    function _badDebt(RateLimitedLendingVault v_) internal view returns (uint256) {
        uint256 d = v_.debtOf(attacker);
        return d > FAIR ? d - FAIR : 0;
    }

    // ------------------------------------------------------------ cap mechanics

    function test_R01_CapIsPerBlockAndVaultWide() public {
        assertEq(prot.blockRoom(), CAP);
        _deposit(address(prot), bob); // a second borrower shares the same room
        vm.prank(attacker);
        prot.borrow(30_000e18);
        assertEq(prot.blockRoom(), 20_000e18);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(RateLimitedLendingVault.BlockCapReached.selector, 30_000e18, 20_000e18));
        prot.borrow(30_000e18);
        vm.prank(bob);
        prot.borrow(20_000e18);
        assertEq(prot.blockRoom(), 0);
        vm.roll(block.number + 1);
        assertEq(prot.blockRoom(), CAP);
        vm.prank(bob);
        prot.borrow(CAP);
    }

    function test_R02_BorrowMaxTakesMinOfLimitAndRoom() public {
        vm.prank(attacker);
        assertEq(prot.borrowMax(), CAP); // limit 150k > room 50k
        vm.roll(block.number + 1);
        vm.prank(attacker);
        assertEq(prot.borrowMax(), CAP);
        vm.roll(block.number + 1);
        vm.prank(attacker);
        assertEq(prot.borrowMax(), CAP); // 150k = fair limit reached
        vm.roll(block.number + 1);
        vm.prank(attacker);
        vm.expectRevert(RateLimitedLendingVault.NothingToBorrow.selector);
        prot.borrowMax();
    }

    function test_R03_ZeroCapRejected() public {
        vm.expectRevert(RateLimitedLendingVault.BadCap.selector);
        new RateLimitedLendingVault(IPayable(payable(PROXY)), DEAD, IReservesPair(address(pair)), LTV, WATCH, 0);
    }

    // ------------------------------------------------------------ worst-case attacker

    /// @notice Pause lands 2 blocks after the swap (the latency seen live). The attacker borrows the maximum in the
    ///         swap block, the next block, and the pause block before the pause tx. Control: every block until dry.
    function test_R04_WorstCaseControlDrainedProtectedBounded() public {
        uint256 swapBlock = block.number;
        _pump();
        assertGt(prot.spotPrice(), 4400e18);
        uint256 limit = prot.available(attacker); // ~337k at the pumped spot
        assertGt(limit, 330_000e18);

        // S and S+1: max borrow on both vaults
        _maxBorrow(ctrl);
        _maxBorrow(prot);
        vm.roll(block.number + 1);
        _maxBorrow(ctrl);
        _maxBorrow(prot);
        // S+2: attacker front-runs the pause tx inside the pause block, then the pause lands
        vm.roll(block.number + 1);
        _maxBorrow(ctrl);
        _maxBorrow(prot);
        assertTrue(_relayLast());
        assertTrue(prot.paused());
        uint256 pauseBlock = block.number;

        // the attacker keeps going every block until the control is dry
        for (uint256 i; i < 10; ++i) {
            vm.roll(block.number + 1);
            _maxBorrow(ctrl);
            vm.prank(attacker);
            vm.expectRevert(Pausable.EnforcedPause.selector);
            prot.borrowMax();
        }

        uint256 bound = CAP * (pauseBlock - swapBlock + 1);
        assertEq(bound, 150_000e18);
        assertEq(prot.debtOf(attacker), bound); // outflow == bound
        assertLe(prot.debtOf(attacker), FAIR); // within fair collateral value
        assertEq(_badDebt(prot), 0);

        assertEq(ctrl.debtOf(attacker), limit); // drained to the full spot limit
        assertEq(_badDebt(ctrl), limit - FAIR); // ~137k bad debt
        assertGt(_badDebt(ctrl), 130_000e18);
    }

    /// @notice Without a cap (cap >= limit) the same attacker drains the protected vault in the swap's next block:
    ///         the window that the cap closes.
    function test_R05_WithoutCapOneBorrowBeatsThePause() public {
        vm.startPrank(owner);
        RateLimitedLendingVault wide = new RateLimitedLendingVault(
            IPayable(payable(PROXY)), address(lsnap), IReservesPair(address(pair)), LTV, WATCH, type(uint256).max
        );
        t1.mint(owner, LIQ);
        t1.approve(address(wide), LIQ);
        wide.supply(LIQ);
        vm.stopPrank();
        _deposit(address(wide), attacker);
        _pump();
        vm.roll(block.number + 1); // swap's next block, pause still 1 block away
        uint256 limit = wide.available(attacker);
        vm.prank(attacker);
        wide.borrowMax();
        assertEq(wide.debtOf(attacker), limit);
        assertGt(_badDebt(wide), 130_000e18);
    }

    /// @notice Any pause latency L blocks: protected outflow <= CAP * (L + 1), bad debt <= max(0, that - FAIR).
    function testFuzz_R06_BoundHoldsForAnyLatency(uint8 latency_) public {
        uint256 lat = bound(uint256(latency_), 0, 12);
        uint256 swapBlock = block.number;
        _pump();
        uint256 limit = prot.available(attacker);
        for (uint256 b; b <= lat; ++b) {
            if (b > 0) vm.roll(block.number + 1);
            _maxBorrow(prot);
        }
        assertTrue(_relayLast());
        uint256 cap = CAP * (block.number - swapBlock + 1);
        uint256 out = prot.debtOf(attacker);
        assertLe(out, cap);
        assertEq(out, cap < limit ? cap : limit);
        assertLe(_badDebt(prot), cap > FAIR ? cap - FAIR : 0);
        vm.roll(block.number + 1);
        vm.prank(attacker);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        prot.borrowMax();
    }

    /// @notice Atomic (same-transaction, flash-style) attack: no after-the-fact pause can stop it, but the cap
    ///         still limits it to one block's room.
    function test_R07_AtomicAttackLimitedToOneBlockRoom() public {
        _pump(); // in a real flash attack the Sync reaches Snapline only after this tx is mined
        vm.prank(attacker);
        prot.borrowMax();
        assertEq(prot.debtOf(attacker), CAP);
        assertFalse(prot.paused()); // the pause had no chance to act inside the tx
    }
}
