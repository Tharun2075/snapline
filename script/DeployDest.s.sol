// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {ProtectedVault} from "../src/ProtectedVault.sol";
import {TestToken} from "../src/TestToken.sol";

/// @title DeployDest
/// @notice Destination chain (Unichain Sepolia, 1301): the vault's asset token and the ProtectedVault,
///         bound to the Unichain callback proxy and to the Tripwire reactive contract. Writes
///         deployments/unichain-sepolia.json.
/// @dev Env: PRIVATE_KEY, TRIPWIRE_ADDRESS (required; deploy the reactive contract first),
///      CALLBACK_PROXY (default Unichain Sepolia proxy), WATCH_ID (default 1),
///      DEST_FUNDING (wei sent to the vault for callback fees, default 0.01 ether).
contract DeployDest is Script {
    /// @notice Unichain Sepolia callback proxy (Reactive docs, origins-and-destinations).
    address internal constant UNICHAIN_SEPOLIA_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;

    /// @notice Runs the deployment.
    function run() external returns (ProtectedVault vault) {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address tripwire = vm.envAddress("TRIPWIRE_ADDRESS");
        address proxy = vm.envOr("CALLBACK_PROXY", UNICHAIN_SEPOLIA_PROXY);
        uint256 watchId = vm.envOr("WATCH_ID", uint256(1));
        uint256 funding = vm.envOr("DEST_FUNDING", uint256(0.01 ether));

        vm.startBroadcast(pk);
        TestToken asset = new TestToken("Tripwire Vault USD", "tvUSD");
        vault = new ProtectedVault{value: funding}(
            IPayable(payable(proxy)), tripwire, IERC20(address(asset)), watchId
        );
        vm.stopBroadcast();

        string memory k = "dest";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "asset", address(asset));
        vm.serializeAddress(k, "callbackProxy", proxy);
        vm.serializeAddress(k, "tripwire", tripwire);
        string memory json = vm.serializeAddress(k, "vault", address(vault));
        vm.writeJson(json, "./deployments/unichain-sepolia.json");

        console2.log("VAULT_ADDRESS=%s", address(vault));
    }
}
