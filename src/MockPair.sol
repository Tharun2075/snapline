// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title MockPair
/// @author Tharun Reddy Kandukuri
/// @notice Minimal constant-product pool for the origin chain (Base Sepolia, 84532). It emits the exact
///         UniswapV2 `Swap`, `Sync`, `Mint` and `Burn` event signatures, so a reactive contract written
///         against it also works against a real UniswapV2 pair. Liquidity is owner-managed (no LP token);
///         swaps are open to anyone, which lets the demo stage an "exploit" swap on demand.
/// @dev Written from the constant-product formula, not copied from Uniswap (GPL). 0.3% fee like V2.
contract MockPair is Ownable {
    using SafeERC20 for IERC20;

    /// @notice First token of the pair (price is quoted as token1 per token0).
    IERC20 public immutable token0;
    /// @notice Second token of the pair.
    IERC20 public immutable token1;

    uint112 private _reserve0;
    uint112 private _reserve1;

    /// @notice UniswapV2 `Mint` signature.
    event Mint(address indexed sender, uint256 amount0, uint256 amount1);
    /// @notice UniswapV2 `Burn` signature.
    event Burn(address indexed sender, uint256 amount0, uint256 amount1, address indexed to);
    /// @notice UniswapV2 `Swap` signature.
    event Swap(
        address indexed sender,
        uint256 amount0In,
        uint256 amount1In,
        uint256 amount0Out,
        uint256 amount1Out,
        address indexed to
    );
    /// @notice UniswapV2 `Sync` signature: post-event reserves. Snapline subscribes to this one.
    event Sync(uint112 reserve0, uint112 reserve1);

    error InsufficientOutput();
    error InsufficientLiquidity();
    error InsufficientInput();
    error InvalidTo();
    error KInvariant();
    error Overflow();
    error BadBps();

    /// @param token0_ First token.
    /// @param token1_ Second token.
    constructor(IERC20 token0_, IERC20 token1_) Ownable(msg.sender) {
        token0 = token0_;
        token1 = token1_;
    }

    /// @notice Current reserves, UniswapV2-compatible shape.
    /// @return reserve0 Reserve of token0.
    /// @return reserve1 Reserve of token1.
    /// @return blockTimestampLast Always 0 (no TWAP oracle in this mock).
    function getReserves()
        external
        view
        returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast)
    {
        return (_reserve0, _reserve1, 0);
    }

    /// @notice Owner adds liquidity by pulling both tokens (needs prior approvals).
    /// @param amount0_ Amount of token0 to add.
    /// @param amount1_ Amount of token1 to add.
    function addLiquidity(uint256 amount0_, uint256 amount1_) external onlyOwner {
        token0.safeTransferFrom(msg.sender, address(this), amount0_);
        token1.safeTransferFrom(msg.sender, address(this), amount1_);
        _update();
        emit Mint(msg.sender, amount0_, amount1_);
    }

    /// @notice Owner removes `bps_` / 10000 of both reserves (a liquidity pull, as in a rug or a bank run).
    /// @param bps_ Share of each reserve to remove, in basis points (1..10000).
    /// @param to_ Recipient of the withdrawn tokens.
    function removeLiquidity(uint256 bps_, address to_) external onlyOwner {
        if (bps_ == 0 || bps_ > 10_000) revert BadBps();
        uint256 amount0 = uint256(_reserve0) * bps_ / 10_000;
        uint256 amount1 = uint256(_reserve1) * bps_ / 10_000;
        token0.safeTransfer(to_, amount0);
        token1.safeTransfer(to_, amount1);
        _update();
        emit Burn(msg.sender, amount0, amount1, to_);
    }

    /// @notice UniswapV2-style low-level swap: send input tokens first, then call this.
    /// @param amount0Out_ Amount of token0 to send out.
    /// @param amount1Out_ Amount of token1 to send out.
    /// @param to_ Recipient of the output.
    function swap(uint256 amount0Out_, uint256 amount1Out_, address to_, bytes calldata) external {
        _swap(amount0Out_, amount1Out_, to_);
    }

    /// @notice One-transaction swap of an exact input (pulls `amountIn_` via transferFrom).
    /// @dev Used by the attack script so one origin tx = one Swap + one Sync event, which keeps latency
    ///      measurement simple.
    /// @param zeroForOne_ True to sell token0 for token1, false for the reverse.
    /// @param amountIn_ Exact input amount.
    /// @param to_ Recipient of the output.
    /// @return amountOut Output amount sent to `to_`.
    function swapExactIn(bool zeroForOne_, uint256 amountIn_, address to_)
        external
        returns (uint256 amountOut)
    {
        (uint256 rIn, uint256 rOut) = zeroForOne_ ? (_reserve0, _reserve1) : (_reserve1, _reserve0);
        amountOut = getAmountOut(amountIn_, rIn, rOut);
        (zeroForOne_ ? token0 : token1).safeTransferFrom(msg.sender, address(this), amountIn_);
        if (zeroForOne_) _swap(0, amountOut, to_);
        else _swap(amountOut, 0, to_);
    }

    /// @notice Constant-product quote with the 0.3% fee.
    /// @param amountIn_ Input amount.
    /// @param reserveIn_ Reserve of the input token.
    /// @param reserveOut_ Reserve of the output token.
    /// @return Output amount.
    function getAmountOut(uint256 amountIn_, uint256 reserveIn_, uint256 reserveOut_)
        public
        pure
        returns (uint256)
    {
        if (amountIn_ == 0) revert InsufficientInput();
        if (reserveIn_ == 0 || reserveOut_ == 0) revert InsufficientLiquidity();
        uint256 inWithFee = amountIn_ * 997;
        return inWithFee * reserveOut_ / (reserveIn_ * 1000 + inWithFee);
    }

    /// @notice Re-reads balances into reserves and emits `Sync` (UniswapV2 `sync()`).
    function sync() external {
        _update();
    }

    function _swap(uint256 amount0Out_, uint256 amount1Out_, address to_) private {
        if (amount0Out_ == 0 && amount1Out_ == 0) revert InsufficientOutput();
        (uint256 r0, uint256 r1) = (_reserve0, _reserve1);
        if (amount0Out_ >= r0 || amount1Out_ >= r1) revert InsufficientLiquidity();
        if (to_ == address(token0) || to_ == address(token1)) revert InvalidTo();
        if (amount0Out_ > 0) token0.safeTransfer(to_, amount0Out_);
        if (amount1Out_ > 0) token1.safeTransfer(to_, amount1Out_);

        uint256 b0 = token0.balanceOf(address(this));
        uint256 b1 = token1.balanceOf(address(this));
        uint256 in0 = b0 > r0 - amount0Out_ ? b0 - (r0 - amount0Out_) : 0;
        uint256 in1 = b1 > r1 - amount1Out_ ? b1 - (r1 - amount1Out_) : 0;
        if (in0 == 0 && in1 == 0) revert InsufficientInput();
        // Fee-adjusted k check, scaled by 1000^2.
        if ((b0 * 1000 - in0 * 3) * (b1 * 1000 - in1 * 3) < r0 * r1 * 1_000_000) revert KInvariant();

        _update();
        emit Swap(msg.sender, in0, in1, amount0Out_, amount1Out_, to_);
    }

    function _update() private {
        uint256 b0 = token0.balanceOf(address(this));
        uint256 b1 = token1.balanceOf(address(this));
        if (b0 > type(uint112).max || b1 > type(uint112).max) revert Overflow();
        // forge-lint: disable-next-line(unsafe-typecast)
        (_reserve0, _reserve1) = (uint112(b0), uint112(b1)); // bounded by the check above
        emit Sync(_reserve0, _reserve1);
    }
}
