// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {TestToken} from "../src/TestToken.sol";
import {LendingVault, IReservesPair} from "../src/LendingVault.sol";
import {_vault} from "./DeployLending.s.sol";

/// @dev The two calls we need from the official Uniswap V2 factory and pair.
interface IUniswapV2FactoryLite {
    function createPair(address tokenA_, address tokenB_) external returns (address pair_);
}

interface IUniswapV2PairLite {
    function mint(address to_) external returns (uint256 liquidity_);
}

/// @title DeployRealPool
/// @notice Real-pool demo, step 1: two test tokens, a pair created by the OFFICIAL Uniswap V2 factory (Unichain
///         Sepolia 0x5C69bEe701ef814a2B6a3EDD4B1652CB9cc5aA6f, Uniswap/sdks sdk-core addresses.ts), seeded through
///         pair.mint, and the unprotected control vault on that pair. Snapline (Lasna) and the protected vault
///         (`DeployLendingVault`) follow, as in the MockPair flow.
/// @dev V2 sorts token0 < token1 and the vaults use token0 as collateral, so the deploy order is picked from the
///      predicted CREATE addresses to make slETH token0. Env: V2_FACTORY, CALLBACK_PROXY, WATCH_ID, LEND_CAP,
///      LEND_LTV_BPS, LEND_LIQUIDITY, SEED0, SEED1.
contract DeployRealPool is Script {
    function run() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        address me = pk != 0 ? vm.addr(pk) : msg.sender;
        uint256 seed0 = vm.envOr("SEED0", uint256(1000e18));
        uint256 seed1 = vm.envOr("SEED1", uint256(2_000_000e18));
        uint256 liq = vm.envOr("LEND_LIQUIDITY", uint256(10_000_000e18));
        uint64 n = vm.getNonce(me);
        bool ethFirst = vm.computeCreateAddress(me, n) < vm.computeCreateAddress(me, n + 1);

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
        TestToken t0;
        TestToken t1;
        if (ethFirst) {
            t0 = new TestToken("Snapline Lend ETH", "slETH");
            t1 = new TestToken("Snapline Lend USD", "slUSD");
        } else {
            t1 = new TestToken("Snapline Lend USD", "slUSD");
            t0 = new TestToken("Snapline Lend ETH", "slETH");
        }
        require(address(t0) < address(t1), "token order");
        address pair = IUniswapV2FactoryLite(vm.envAddress("V2_FACTORY")).createPair(address(t0), address(t1));
        t0.mint(pair, seed0);
        t1.mint(pair, seed1);
        IUniswapV2PairLite(pair).mint(me);
        LendingVault ctrl = _vault(
            0, IPayable(payable(vm.envAddress("CALLBACK_PROXY"))), 0x000000000000000000000000000000000000dEaD,
            IReservesPair(pair), vm.envOr("LEND_LTV_BPS", uint256(7500)), vm.envUint("WATCH_ID"),
            vm.envOr("LEND_CAP", uint256(0))
        );
        t1.mint(me, liq);
        t1.approve(address(ctrl), liq);
        ctrl.supply(liq);
        vm.stopBroadcast();

        console2.log("REAL_PAIR=%s", pair);
        console2.log("REAL_TOKEN0=%s", address(t0));
        console2.log("REAL_TOKEN1=%s", address(t1));
        console2.log("REAL_CONTROL=%s", address(ctrl));
    }
}

/// @title DeployRealVault
/// @notice Real-pool demo, step 3: the protected vault on the official pair, funded for callback fees and supplied
///         with the same liquidity as the control vault.
/// @dev The vault's authorised sender is whatever the callback proxy writes into the first payload argument. On
///      Unichain Sepolia that is the Snapline contract address (pause tx 0x89557c2a... of the lending demo), so set
///      RVM_ID=<Snapline>. On Ethereum Sepolia it was the deployer EOA (the default here); the wrong one makes every
///      pause revert with CallbackNotAuthorized. Env: REAL_PAIR, CALLBACK_PROXY, WATCH_ID, LEND_CAP, RVM_ID,
///      DEST_FUNDING, LEND_LTV_BPS, LEND_LIQUIDITY.
contract DeployRealVault is Script {
    function run() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        address me = pk != 0 ? vm.addr(pk) : msg.sender;
        uint256 liq = vm.envOr("LEND_LIQUIDITY", uint256(10_000_000e18));
        IReservesPair pair = IReservesPair(vm.envAddress("REAL_PAIR"));

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
        LendingVault prot = _vault(
            vm.envOr("DEST_FUNDING", uint256(0.01 ether)),
            IPayable(payable(vm.envAddress("CALLBACK_PROXY"))),
            vm.envOr("RVM_ID", me),
            pair,
            vm.envOr("LEND_LTV_BPS", uint256(7500)),
            vm.envUint("WATCH_ID"),
            vm.envOr("LEND_CAP", uint256(0))
        );
        TestToken t1 = TestToken(address(pair.token1()));
        t1.mint(me, liq);
        t1.approve(address(prot), liq);
        prot.supply(liq);
        vm.stopBroadcast();

        console2.log("REAL_VAULT=%s", address(prot));
    }
}
