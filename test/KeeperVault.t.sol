// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {KeeperVault} from "../src/KeeperVault.sol";
import {ProtectedVault} from "../src/ProtectedVault.sol";
import {TestToken} from "../src/TestToken.sol";

/// @notice The keeper baseline vault: only the keeper (or owner) pauses, only the owner un-pauses, and no
///         Reactive callback can reach it.
contract KeeperVaultTest is Test {
    address internal constant PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address internal owner = makeAddr("owner");
    address internal keeper = makeAddr("keeper");
    address internal user = makeAddr("user");
    TestToken internal asset;
    KeeperVault internal vault;

    function setUp() public {
        vm.startPrank(owner);
        asset = new TestToken("Vault USD", "vUSD");
        vault = new KeeperVault(IPayable(payable(PROXY)), IERC20(address(asset)), keeper);
        vm.stopPrank();
        asset.mint(user, 100e18);
        vm.startPrank(user);
        asset.approve(address(vault), type(uint256).max);
        vault.deposit(100e18);
        vm.stopPrank();
    }

    function test_KeeperPauseBlocksWithdraw() public {
        vm.expectEmit(address(vault));
        emit KeeperVault.KeeperPaused(keeper, 1600e18, 1);
        vm.expectEmit(address(vault));
        emit ProtectedVault.VaultPaused(0, 0, 1600e18, 1);
        vm.prank(keeper);
        assertTrue(vault.keeperPause(1600e18, 1));
        assertTrue(vault.paused());
        vm.prank(user);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.withdraw(10e18);
    }

    function test_SecondKeeperPauseIsNoOp() public {
        vm.startPrank(keeper);
        vault.keeperPause(1, 1);
        vm.expectEmit(address(vault));
        emit ProtectedVault.Conflict(0, 0, 1);
        assertFalse(vault.keeperPause(1, 1));
        vm.stopPrank();
    }

    function testFuzz_StrangerCannotKeeperPause(address caller_) public {
        vm.assume(caller_ != keeper);
        vm.prank(caller_);
        vm.expectRevert(KeeperVault.NotKeeper.selector);
        vault.keeperPause(1, 1);
    }

    function test_KeeperCannotUnpauseOnlyOwner() public {
        vm.prank(keeper);
        vault.keeperPause(1, 1);
        vm.prank(keeper);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, keeper));
        vault.unpause();
        vm.prank(owner);
        vault.unpause();
        vm.prank(user);
        vault.withdraw(10e18);
        assertEq(vault.balanceOf(user), 90e18);
    }

    function test_ReactiveCallbackCannotPause() public {
        // Even through the real proxy, a callback carries a reactive sender that is never 0x...dEaD's key.
        vm.prank(PROXY);
        vm.expectRevert();
        vault.pause(makeAddr("anyReactive"), 0, 1, 1, 1);
        assertFalse(vault.paused());
    }
}
