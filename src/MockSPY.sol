// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockERC20} from "./MockERC20.sol";

/// @notice Mock tokenized SPY (Stock Token) for Robinhood Chain testnet demos.
/// Anyone can claim test tokens from the faucet once per cooldown window.
contract MockSPY is MockERC20 {
    uint256 public constant FAUCET_AMOUNT = 1_000 ether;
    uint256 public constant FAUCET_COOLDOWN = 1 hours;
    mapping(address => uint256) public lastClaim;

    event FaucetClaim(address indexed user, uint256 amount);

    constructor() MockERC20("Mock SPY Stock Token", "mSPY") {}

    function faucet() external {
        require(lastClaim[msg.sender] == 0 || block.timestamp >= lastClaim[msg.sender] + FAUCET_COOLDOWN, "cooldown");
        lastClaim[msg.sender] = block.timestamp;
        _mint(msg.sender, FAUCET_AMOUNT);
        emit FaucetClaim(msg.sender, FAUCET_AMOUNT);
    }

    /// @notice Ownerless test mint for seeding demo liquidity.
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
