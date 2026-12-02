// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice Mock price oracle for a tokenized stock.
///
/// It tracks two prices that matter for tokenized equities:
///  - `price`: where the Stock Token trades onchain right now (24/7).
///  - `lastClose`: the underlying stock's most recent regular-session close.
///
/// When US markets are closed, the onchain token can drift away from the last
/// close (premium/discount). That drift is exactly what StockToken Sentinel
/// watches, because collateral valued at a stale close can look safer than it is.
contract MockOracle {
    address public owner;

    /// @notice Current onchain Stock Token price, USD scaled by 1e18.
    uint256 public price;
    /// @notice Underlying stock's last regular-session close, USD scaled by 1e18.
    uint256 public lastClose;
    /// @notice Whether the underlying US market is in regular session.
    bool public marketOpen;
    uint256 public updatedAt;

    event PriceUpdated(uint256 price, uint256 lastClose, bool marketOpen);

    modifier onlyOwner() {
        require(msg.sender == owner, "not owner");
        _;
    }

    constructor(uint256 initialPrice) {
        owner = msg.sender;
        price = initialPrice;
        lastClose = initialPrice;
        marketOpen = true;
        updatedAt = block.timestamp;
    }

    function setPrice(uint256 newPrice) external onlyOwner {
        price = newPrice;
        updatedAt = block.timestamp;
        emit PriceUpdated(price, lastClose, marketOpen);
    }

    function setLastClose(uint256 newLastClose) external onlyOwner {
        lastClose = newLastClose;
        updatedAt = block.timestamp;
        emit PriceUpdated(price, lastClose, marketOpen);
    }

    function setMarketOpen(bool open) external onlyOwner {
        marketOpen = open;
        updatedAt = block.timestamp;
        emit PriceUpdated(price, lastClose, marketOpen);
    }

    /// @notice Simulate an off-hours move: set trading price and market state at once.
    function simulateOffHours(uint256 newPrice) external onlyOwner {
        price = newPrice;
        marketOpen = false;
        updatedAt = block.timestamp;
        emit PriceUpdated(price, lastClose, marketOpen);
    }

    /// @notice Signed premium of the onchain token vs the last close, in bps.
    /// Positive = token trades above last close; negative = discount.
    function premiumBps() public view returns (int256) {
        if (lastClose == 0) return 0;
        int256 diff = int256(price) - int256(lastClose);
        return (diff * 10_000) / int256(lastClose);
    }

    function getPrice() external view returns (uint256) {
        return price;
    }
}
