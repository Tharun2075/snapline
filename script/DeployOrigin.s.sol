// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockPair} from "../src/MockPair.sol";
import {TestToken} from "../src/TestToken.sol";

/// @title DeployOrigin
/// @notice Origin chain (Base Sepolia, 84532): two test tokens, the MockPair, and seed liquidity.
///         Writes the addresses to deployments/base-sepolia.json.
/// @dev Signer: keystore via script/signed.sh (--account), or PRIVATE_KEY as fallback.
///      Env: SEED0 / SEED1 (optional, wei; default 1000e18 / 2_000_000e18).
contract DeployOrigin is Script {
    /// @notice Runs the deployment.
    function run() external returns (MockPair pair) {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0)); // 0 = keystore signer from script/signed.sh (--account)
        uint256 seed0 = vm.envOr("SEED0", uint256(1000e18));
        uint256 seed1 = vm.envOr("SEED1", uint256(2_000_000e18));
        address me = pk != 0 ? vm.addr(pk) : msg.sender;

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
        TestToken t0 = new TestToken("Snapline Test ETH", "snETH");
        TestToken t1 = new TestToken("Snapline Test USD", "snUSD");
        pair = new MockPair(IERC20(address(t0)), IERC20(address(t1)));
        t0.mint(me, seed0);
        t1.mint(me, seed1);
        t0.approve(address(pair), seed0);
        t1.approve(address(pair), seed1);
        pair.addLiquidity(seed0, seed1);
        vm.stopBroadcast();

        string memory k = "origin";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "token0", address(t0));
        vm.serializeAddress(k, "token1", address(t1));
        string memory json = vm.serializeAddress(k, "pair", address(pair));
        vm.writeJson(json, "./deployments/base-sepolia.json");

        console2.log("PAIR_ADDRESS=%s", address(pair));
        console2.log("TOKEN0_ADDRESS=%s", address(t0));
        console2.log("TOKEN1_ADDRESS=%s", address(t1));
    }
}
