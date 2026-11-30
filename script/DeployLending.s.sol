// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {MockPair} from "../src/MockPair.sol";
import {TestToken} from "../src/TestToken.sol";
import {LendingVault, IReservesPair} from "../src/LendingVault.sol";

/// @title DeployLendingPool
/// @notice Lending demo, step 1 (Unichain Sepolia): two test tokens, a fresh MockPair with seed liquidity, and the
///         unprotected control LendingVault (reactive sender 0x...dEaD, so nothing but its owner can pause it).
///         Snapline (step 2, `make deploy-lending-snapline`) needs this pair's address; the protected vault
///         (step 3) needs Snapline's.
/// @dev Signer: keystore via script/signed.sh (--account), or PRIVATE_KEY as fallback.
///      Env: CALLBACK_PROXY, WATCH_ID, LEND_LTV_BPS (default 7500), LEND_LIQUIDITY (wei, default 10_000_000e18),
///      SEED0 / SEED1 (default 1000e18 / 2_000_000e18).
contract DeployLendingPool is Script {
    function run() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        address me = pk != 0 ? vm.addr(pk) : msg.sender;
        uint256 seed0 = vm.envOr("SEED0", uint256(1000e18));
        uint256 seed1 = vm.envOr("SEED1", uint256(2_000_000e18));
        uint256 liq = vm.envOr("LEND_LIQUIDITY", uint256(10_000_000e18));
        uint256 ltv = vm.envOr("LEND_LTV_BPS", uint256(7500));

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
        TestToken t0 = new TestToken("Snapline Lend ETH", "slETH");
        TestToken t1 = new TestToken("Snapline Lend USD", "slUSD");
        MockPair pair = new MockPair(IERC20(address(t0)), IERC20(address(t1)));
        t0.mint(me, seed0);
        t1.mint(me, seed1 + liq);
        t0.approve(address(pair), seed0);
        t1.approve(address(pair), seed1);
        pair.addLiquidity(seed0, seed1);
        LendingVault ctrl = new LendingVault(
            IPayable(payable(vm.envAddress("CALLBACK_PROXY"))),
            0x000000000000000000000000000000000000dEaD,
            IReservesPair(address(pair)),
            ltv,
            vm.envUint("WATCH_ID")
        );
        t1.approve(address(ctrl), liq);
        ctrl.supply(liq);
        vm.stopBroadcast();

        console2.log("LEND_PAIR=%s", address(pair));
        console2.log("LEND_TOKEN0=%s", address(t0));
        console2.log("LEND_TOKEN1=%s", address(t1));
        console2.log("LEND_CONTROL=%s", address(ctrl));
    }
}

/// @title DeployLendingVault
/// @notice Lending demo, step 3 (Unichain Sepolia): the protected LendingVault on the same pair, bound to the
///         callback proxy and the same-chain Snapline, funded for callback fees and supplied with the same liquidity.
/// @dev Env: LEND_PAIR, LEND_SNAPLINE, CALLBACK_PROXY, WATCH_ID, DEST_FUNDING, LEND_LTV_BPS, LEND_LIQUIDITY.
contract DeployLendingVault is Script {
    function run() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        address me = pk != 0 ? vm.addr(pk) : msg.sender;
        uint256 liq = vm.envOr("LEND_LIQUIDITY", uint256(10_000_000e18));
        IReservesPair pair = IReservesPair(vm.envAddress("LEND_PAIR"));

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
        LendingVault prot = new LendingVault{value: vm.envOr("DEST_FUNDING", uint256(0.01 ether))}(
            IPayable(payable(vm.envAddress("CALLBACK_PROXY"))),
            vm.envAddress("LEND_SNAPLINE"),
            pair,
            vm.envOr("LEND_LTV_BPS", uint256(7500)),
            vm.envUint("WATCH_ID")
        );
        TestToken t1 = TestToken(address(pair.token1()));
        t1.mint(me, liq);
        t1.approve(address(prot), liq);
        prot.supply(liq);
        vm.stopBroadcast();

        console2.log("LEND_VAULT=%s", address(prot));
    }
}
