// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";

/// @title MockSystemContract
/// @notice Test double for the Reactive Omni system contract at 0x8888...8888. Records subscriptions and
///         callback requests so tests can assert on them and replay callbacks to a destination contract.
/// @dev Home-made because Reactive-Network/reactive-test-lib targets the legacy API (Callback events, RVM ids)
///      and has no `requestCallbackV_1_0`. Its code is etched at the system address with `vm.etch`.
contract MockSystemContract {
    struct Sub {
        uint256 chainId;
        address contractAddr;
        uint256 topic0;
        address subscriber;
        bool active;
    }

    /// @notice Every subscription ever made (inactive after unsubscribe).
    Sub[] public subs;
    /// @notice Every callback request, in order.
    ISystemContract.CallbackConfiguration_V_1_0[] internal _callbacks;
    /// @notice Requesting reactive contract for each entry of `_callbacks`.
    address[] public callbackSenders;
    /// @notice When true, `requestCallbackV_1_0` reverts (to test the try/catch path).
    bool public failCallbacks;

    /// @notice Records a subscription.
    function subscribe(uint256 chainId_, address contract_, uint256 topic0_, uint256, uint256, uint256)
        external
    {
        subs.push(Sub(chainId_, contract_, topic0_, msg.sender, true));
    }

    /// @notice Marks a matching subscription inactive.
    function unsubscribe(uint256 chainId_, address contract_, uint256 topic0_, uint256, uint256, uint256)
        external
    {
        for (uint256 i; i < subs.length; ++i) {
            Sub storage s = subs[i];
            if (
                s.active && s.subscriber == msg.sender && s.chainId == chainId_ && s.contractAddr == contract_
                    && s.topic0 == topic0_
            ) {
                s.active = false;
                return;
            }
        }
        revert("MockSystem: no such subscription");
    }

    /// @notice Records a callback request.
    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config_) external {
        require(!failCallbacks, "MockSystem: callbacks disabled");
        _callbacks.push(config_);
        callbackSenders.push(msg.sender);
    }

    /// @notice Test switch for failing callback requests.
    function setFailCallbacks(bool fail_) external {
        failCallbacks = fail_;
    }

    /// @notice Number of callback requests so far.
    function callbackCount() external view returns (uint256) {
        return _callbacks.length;
    }

    /// @notice Callback request `i_`.
    function callbackAt(uint256 i_)
        external
        view
        returns (ISystemContract.CallbackConfiguration_V_1_0 memory)
    {
        return _callbacks[i_];
    }

    /// @notice Number of active subscriptions held by `subscriber_`.
    function activeSubscriptions(address subscriber_) external view returns (uint256 n) {
        for (uint256 i; i < subs.length; ++i) {
            if (subs[i].active && subs[i].subscriber == subscriber_) ++n;
        }
    }

    /// @notice True when `subscriber_` holds an active subscription to (chain, contract, topic0).
    function isSubscribed(address subscriber_, uint256 chainId_, address contract_, uint256 topic0_)
        external
        view
        returns (bool)
    {
        for (uint256 i; i < subs.length; ++i) {
            Sub storage s = subs[i];
            if (
                s.active && s.subscriber == subscriber_ && s.chainId == chainId_
                    && s.contractAddr == contract_ && s.topic0 == topic0_
            ) return true;
        }
        return false;
    }

    /// @notice No debt in tests.
    function debt(address) external pure returns (uint256) {
        return 0;
    }

    receive() external payable {}
}
