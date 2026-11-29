// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title TestToken
/// @author Tharun Reddy Kandukuri
/// @notice Freely mintable ERC-20 for testnet demos only. It has no value and no access control on purpose,
///         so anyone reproducing the Snapline loop can mint what they need.
contract TestToken is ERC20 {
    /// @param name_ Token name.
    /// @param symbol_ Token symbol.
    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {}

    /// @notice Mints `amount_` tokens to `to_`. Testnet faucet; anyone may call it.
    /// @param to_ Recipient of the new tokens.
    /// @param amount_ Amount to mint, in 18-decimal units.
    function mint(address to_, uint256 amount_) external {
        _mint(to_, amount_);
    }
}
