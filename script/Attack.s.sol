// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {MockPair} from "../src/MockPair.sol";
import {TestToken} from "../src/TestToken.sol";

/// @title Attack
/// @notice Simulated oracle-manipulation swap on the origin pair: mints test token0 and dumps it into the
///         pool in ONE transaction, moving the spot price past the Snapline threshold.
/// @dev Signer: keystore via script/signed.sh (--account), or PRIVATE_KEY as fallback.
///      Env: PAIR_ADDRESS (required), ATTACK_AMOUNT (wei of token0, default 100e18, about a 17%
///      price drop on the default 1000e18 seed), ATTACK_ZERO_FOR_ONE (default true).
contract Attack is Script {
    /// @notice Runs the attack swap.
    function run() external returns (uint256 amountOut) {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0)); // 0 = keystore signer from script/signed.sh (--account)
        MockPair pair = MockPair(vm.envAddress("PAIR_ADDRESS"));
        uint256 amountIn = vm.envOr("ATTACK_AMOUNT", uint256(100e18));
        bool zeroForOne = vm.envOr("ATTACK_ZERO_FOR_ONE", true);
        address me = pk != 0 ? vm.addr(pk) : msg.sender;
        TestToken tin = TestToken(address(zeroForOne ? pair.token0() : pair.token1()));

        (uint112 r0, uint112 r1,) = pair.getReserves();
        console2.log("reserves before: %s / %s", uint256(r0), uint256(r1));

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();
        tin.mint(me, amountIn);
        tin.approve(address(pair), amountIn);
        amountOut = pair.swapExactIn(zeroForOne, amountIn, me);
        vm.stopBroadcast();

        (r0, r1,) = pair.getReserves();
        console2.log("reserves after:  %s / %s", uint256(r0), uint256(r1));
        console2.log("amountOut: %s", amountOut);
    }
}
