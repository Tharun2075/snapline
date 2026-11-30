// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, Vm} from "forge-std/Test.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Snapline} from "../../src/Snapline.sol";
import {ProtectedVault} from "../../src/ProtectedVault.sol";
import {MockPair} from "../../src/MockPair.sol";
import {TestToken} from "../../src/TestToken.sol";
import {MockSystemContract} from "./MockSystemContract.sol";

/// @notice Shared setup: all three chains simulated in one EVM. The reactive hop is played by calling
///         `react()` as the system contract with LogRecords built from the real events our contracts emit;
///         the callback hop is played by replaying each recorded callback request through the proxy address,
///         with the first payload word overwritten by Snapline's address the way Reactive Network does it.
abstract contract SnaplineBase is Test {
    address internal constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address internal constant PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1; // Unichain Sepolia
    uint256 internal constant ORIGIN = 84_532; // Base Sepolia
    uint256 internal constant DEST = 1301; // Unichain Sepolia
    uint256 internal constant WATCH = 1;

    uint256 internal constant PRICE_BPS = 500; // 5 %
    uint256 internal constant DEPTH_BPS = 3000; // 30 %
    uint256 internal constant REFRESH = 60;
    uint256 internal constant RETRY = 30;
    uint64 internal constant CB_GAS = 1_000_000;

    uint256 internal constant SEED0 = 1000e18; // token0 (e.g. tETH)
    uint256 internal constant SEED1 = 2_000_000e18; // token1 (e.g. tUSD), price 2000

    address internal owner = makeAddr("owner");
    address internal attacker = makeAddr("attacker");
    address internal attacker2 = makeAddr("attacker2");
    address internal user = makeAddr("user");

    MockSystemContract internal sys;
    TestToken internal t0;
    TestToken internal t1;
    MockPair internal pair;
    TestToken internal asset;
    Snapline internal snap;
    ProtectedVault internal vault;

    uint256 private _txCounter = 1;

    function setUp() public virtual {
        vm.etch(SYSTEM, address(new MockSystemContract()).code);
        sys = MockSystemContract(payable(SYSTEM));
        vm.deal(owner, 100 ether);

        vm.startPrank(owner);
        t0 = new TestToken("Test ETH", "tETH");
        t1 = new TestToken("Test USD", "tUSD");
        pair = new MockPair(IERC20(address(t0)), IERC20(address(t1)));
        t0.mint(owner, SEED0);
        t1.mint(owner, SEED1);
        t0.approve(address(pair), SEED0);
        t1.approve(address(pair), SEED1);
        pair.addLiquidity(SEED0, SEED1);

        snap = _deploySnapline();
        asset = new TestToken("Vault USD", "vUSD");
        vault = new ProtectedVault(IPayable(payable(PROXY)), address(snap), IERC20(address(asset)), WATCH);
        snap.setVault(address(vault));
        vm.stopPrank();

        _reactSync(SEED0, SEED1); // first Sync sets the baseline
    }

    function _deploySnapline() internal returns (Snapline) {
        return new Snapline{value: 1 ether}(
            ORIGIN, address(pair), DEST, WATCH, PRICE_BPS, DEPTH_BPS, REFRESH, RETRY, CB_GAS, 0, 0
        );
    }

    // ------------------------------------------------------------ reactive hop

    function _react(IReactive.LogRecord memory log_) internal {
        vm.prank(SYSTEM);
        snap.react(log_);
    }

    function _syncLog(uint256 r0_, uint256 r1_) internal returns (IReactive.LogRecord memory) {
        return IReactive.LogRecord({
            chainId: ORIGIN,
            contractAddress: address(pair),
            topic0: snap.SYNC_TOPIC0(),
            topic1: 0,
            topic2: 0,
            topic3: 0,
            data: abi.encode(r0_, r1_),
            blockNumber: block.number,
            opCode: 1,
            blockHash: 0,
            txHash: _txCounter++,
            logIndex: 0
        });
    }

    function _reactSync(uint256 r0_, uint256 r1_) internal {
        _react(_syncLog(r0_, r1_));
    }

    /// @dev Converts a recorded EVM log into the LogRecord the system contract would deliver.
    function _toRecord(Vm.Log memory l_, uint256 chainId_) internal returns (IReactive.LogRecord memory r) {
        r.chainId = chainId_;
        r.contractAddress = l_.emitter;
        r.opCode = l_.topics.length;
        if (l_.topics.length > 0) r.topic0 = uint256(l_.topics[0]);
        if (l_.topics.length > 1) r.topic1 = uint256(l_.topics[1]);
        if (l_.topics.length > 2) r.topic2 = uint256(l_.topics[2]);
        if (l_.topics.length > 3) r.topic3 = uint256(l_.topics[3]);
        r.data = l_.data;
        r.blockNumber = block.number;
        r.txHash = _txCounter++;
    }

    /// @dev Delivers every log of `logs_` from `emitter_` that Snapline subscribes to.
    function _deliver(Vm.Log[] memory logs_, address emitter_, uint256 chainId_) internal {
        for (uint256 i; i < logs_.length; ++i) {
            if (logs_[i].emitter != emitter_) continue;
            uint256 t0_ = uint256(logs_[i].topics[0]);
            if (
                t0_ == snap.SYNC_TOPIC0() || t0_ == snap.VAULT_PAUSED_TOPIC0()
                    || t0_ == snap.VAULT_UNPAUSED_TOPIC0()
            ) {
                _react(_toRecord(logs_[i], chainId_));
            }
        }
    }

    /// @dev Real swap on the MockPair, then delivers its Sync to Snapline.
    function _swapAndReact(address who_, bool zeroForOne_, uint256 amountIn_) internal {
        TestToken tin = zeroForOne_ ? t0 : t1;
        tin.mint(who_, amountIn_);
        vm.startPrank(who_);
        tin.approve(address(pair), amountIn_);
        vm.recordLogs();
        pair.swapExactIn(zeroForOne_, amountIn_, who_);
        vm.stopPrank();
        _deliver(vm.getRecordedLogs(), address(pair), ORIGIN);
    }

    // ------------------------------------------------------------ callback hop

    /// @dev Replays callback request `i_` through the proxy; returns the vault's logs.
    function _relay(uint256 i_) internal returns (Vm.Log[] memory logs) {
        ISystemContract.CallbackConfiguration_V_1_0 memory cfg = sys.callbackAt(i_);
        bytes memory payload = cfg.payload;
        address sender = sys.callbackSenders(i_);
        // Reactive Network overwrites the first argument (bytes 4..36) with the requesting contract.
        assembly {
            mstore(add(payload, 36), sender)
        }
        vm.recordLogs();
        vm.prank(PROXY);
        (bool ok,) = cfg.recipient.call{gas: cfg.gasLimit}(payload);
        assertTrue(ok, "callback reverted");
        logs = vm.getRecordedLogs();
    }

    /// @dev Relay plus the feedback hop (vault events back into Snapline).
    function _relayAndFeedback(uint256 i_) internal {
        _deliver(_relay(i_), address(vault), DEST);
    }

    /// @dev Runs `fn` by the vault owner and feeds the vault's events back into Snapline.
    function _ownerVaultCallAndFeedback(bytes memory call_) internal {
        vm.recordLogs();
        vm.prank(owner);
        (bool ok,) = address(vault).call(call_);
        assertTrue(ok, "owner call failed");
        _deliver(vm.getRecordedLogs(), address(vault), DEST);
    }

    function _countConflicts(Vm.Log[] memory logs_) internal pure returns (uint256 n) {
        bytes32 sig = keccak256("Conflict(uint256,uint256,uint8)");
        for (uint256 i; i < logs_.length; ++i) {
            if (logs_[i].topics.length > 0 && logs_[i].topics[0] == sig) ++n;
        }
    }

    function _decodePause(uint256 i_)
        internal
        view
        returns (uint256 watchId, uint256 epoch, uint256 price, uint8 reason)
    {
        bytes memory payload = sys.callbackAt(i_).payload;
        bytes memory args = new bytes(payload.length - 4);
        for (uint256 j; j < args.length; ++j) {
            args[j] = payload[j + 4];
        }
        (, watchId, epoch, price, reason) = abi.decode(args, (address, uint256, uint256, uint256, uint8));
    }
}
