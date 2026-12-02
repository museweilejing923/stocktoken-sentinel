// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockERC20} from "./MockERC20.sol";

/// @notice Mock dollar stablecoin borrowed against tokenized-stock collateral.
contract MockFUSD is MockERC20 {
    uint256 public constant FAUCET_AMOUNT = 10_000 ether;
    uint256 public constant FAUCET_COOLDOWN = 1 hours;
    mapping(address => uint256) public lastClaim;

    event FaucetClaim(address indexed user, uint256 amount);

    constructor() MockERC20("Mock Florin USD", "mFUSD") {}

    function faucet() external {
        require(lastClaim[msg.sender] == 0 || block.timestamp >= lastClaim[msg.sender] + FAUCET_COOLDOWN, "cooldown");
        lastClaim[msg.sender] = block.timestamp;
        _mint(msg.sender, FAUCET_AMOUNT);
        emit FaucetClaim(msg.sender, FAUCET_AMOUNT);
    }

    /// @notice Ownerless test mint for seeding vault liquidity.
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
