// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockSPY} from "./MockSPY.sol";
import {MockFUSD} from "./MockFUSD.sol";
import {MockOracle} from "./MockOracle.sol";

/// @notice Lending vault: deposit tokenized SPY collateral, borrow FUSD.
///
/// Health factor (HF) = collateralValue * liquidationThreshold / debt,
/// scaled by 1e18. HF < 1e18 means the position can be liquidated.
///
/// Users can also fund a protection reserve (SPY for collateral top-ups and
/// FUSD for partial repayments). Only the RiskEngine may spend the reserve,
/// and only to defend the same user's position.
contract SentinelVault {
    MockSPY public immutable spy;
    MockFUSD public immutable fusd;
    MockOracle public immutable oracle;

    address public owner;
    address public riskEngine;

    uint256 public constant LTV_BPS = 7_000; // max borrow = 70% of collateral value
    uint256 public constant LIQ_THRESHOLD_BPS = 8_000; // HF uses 80%
    uint256 public constant LIQ_BONUS_BPS = 500; // 5% liquidation bonus

    struct Position {
        uint256 collateral; // mSPY amount
        uint256 debt; // mFUSD amount
        uint256 spyReserve; // mSPY held for automatic top-ups
        uint256 fusdReserve; // mFUSD held for automatic repayments
    }

    mapping(address => Position) public positions;

    event Deposit(address indexed user, uint256 amount);
    event Withdraw(address indexed user, uint256 amount);
    event Borrow(address indexed user, uint256 amount);
    event Repay(address indexed user, uint256 amount);
    event ReserveFunded(address indexed user, uint256 spyAmount, uint256 fusdAmount);
    event CollateralToppedUp(address indexed user, uint256 amount);
    event DebtRepaidFromReserve(address indexed user, uint256 amount);
    event Liquidated(address indexed user, address indexed liquidator, uint256 repaid, uint256 seized);

    modifier onlyOwner() {
        require(msg.sender == owner, "not owner");
        _;
    }

    modifier onlyRiskEngine() {
        require(msg.sender == riskEngine, "not risk engine");
        _;
    }

    constructor(MockSPY _spy, MockFUSD _fusd, MockOracle _oracle) {
        spy = _spy;
        fusd = _fusd;
        oracle = _oracle;
        owner = msg.sender;
    }

    function setRiskEngine(address engine) external onlyOwner {
        riskEngine = engine;
    }

    // --- user actions ---

    function deposit(uint256 amount) external {
        require(amount > 0, "zero");
        require(spy.transferFrom(msg.sender, address(this), amount), "transfer");
        positions[msg.sender].collateral += amount;
        emit Deposit(msg.sender, amount);
    }

    function withdraw(uint256 amount) external {
        Position storage p = positions[msg.sender];
        require(p.collateral >= amount, "collateral");
        p.collateral -= amount;
        require(_healthFactor(p) >= 1e18 || p.debt == 0, "would liquidate");
        require(spy.transfer(msg.sender, amount), "transfer");
        emit Withdraw(msg.sender, amount);
    }

    function borrow(uint256 amount) external {
        require(amount > 0, "zero");
        Position storage p = positions[msg.sender];
        uint256 maxBorrow = (collateralValue(p.collateral) * LTV_BPS) / 10_000;
        require(p.debt + amount <= maxBorrow, "exceeds LTV");
        require(fusd.balanceOf(address(this)) >= amount, "no liquidity");
        p.debt += amount;
        require(fusd.transfer(msg.sender, amount), "transfer");
        emit Borrow(msg.sender, amount);
    }

    function repay(uint256 amount) external {
        Position storage p = positions[msg.sender];
        uint256 pay = amount > p.debt ? p.debt : amount;
        require(pay > 0, "no debt");
        require(fusd.transferFrom(msg.sender, address(this), pay), "transfer");
        p.debt -= pay;
        emit Repay(msg.sender, pay);
    }

    /// @notice Fund the protection reserve the RiskEngine can spend on your behalf.
    function fundReserve(uint256 spyAmount, uint256 fusdAmount) external {
        Position storage p = positions[msg.sender];
        if (spyAmount > 0) {
            require(spy.transferFrom(msg.sender, address(this), spyAmount), "spy transfer");
            p.spyReserve += spyAmount;
        }
        if (fusdAmount > 0) {
            require(fusd.transferFrom(msg.sender, address(this), fusdAmount), "fusd transfer");
            p.fusdReserve += fusdAmount;
        }
        emit ReserveFunded(msg.sender, spyAmount, fusdAmount);
    }

    function withdrawReserve(uint256 spyAmount, uint256 fusdAmount) external {
        Position storage p = positions[msg.sender];
        require(p.spyReserve >= spyAmount && p.fusdReserve >= fusdAmount, "reserve");
        p.spyReserve -= spyAmount;
        p.fusdReserve -= fusdAmount;
        if (spyAmount > 0) require(spy.transfer(msg.sender, spyAmount), "spy transfer");
        if (fusdAmount > 0) require(fusd.transfer(msg.sender, fusdAmount), "fusd transfer");
    }

    // --- risk engine actions (defend the same user's position only) ---

    /// @notice Move reserve SPY into the user's collateral.
    function topUpCollateral(address user, uint256 amount) external onlyRiskEngine returns (uint256 moved) {
        Position storage p = positions[user];
        moved = amount > p.spyReserve ? p.spyReserve : amount;
        if (moved == 0) return 0;
        p.spyReserve -= moved;
        p.collateral += moved;
        emit CollateralToppedUp(user, moved);
    }

    /// @notice Repay the user's debt from their FUSD reserve.
    function repayFromReserve(address user, uint256 amount) external onlyRiskEngine returns (uint256 repaid) {
        Position storage p = positions[user];
        repaid = amount;
        if (repaid > p.fusdReserve) repaid = p.fusdReserve;
        if (repaid > p.debt) repaid = p.debt;
        if (repaid == 0) return 0;
        p.fusdReserve -= repaid;
        p.debt -= repaid;
        emit DebtRepaidFromReserve(user, repaid);
    }

    // --- liquidation ---

    function liquidate(address user) external {
        Position storage p = positions[user];
        require(p.debt > 0, "no debt");
        require(_healthFactor(p) < 1e18, "healthy");
        uint256 repaid = p.debt;
        require(fusd.transferFrom(msg.sender, address(this), repaid), "transfer");
        uint256 price = oracle.getPrice();
        uint256 seized = (repaid * 1e18 * (10_000 + LIQ_BONUS_BPS)) / (price * 10_000);
        if (seized > p.collateral) seized = p.collateral;
        p.collateral -= seized;
        p.debt = 0;
        require(spy.transfer(msg.sender, seized), "transfer");
        emit Liquidated(user, msg.sender, repaid, seized);
    }

    // --- views ---

    function collateralValue(uint256 collateral) public view returns (uint256) {
        return (collateral * oracle.getPrice()) / 1e18;
    }

    function healthFactor(address user) external view returns (uint256) {
        return _healthFactor(positions[user]);
    }

    function _healthFactor(Position storage p) internal view returns (uint256) {
        if (p.debt == 0) return type(uint256).max;
        // HF(1e18) = collateral * price * threshold / (10000 * debt)
        return (p.collateral * oracle.getPrice() * LIQ_THRESHOLD_BPS) / (10_000 * p.debt);
    }

    /// @notice Price at which HF hits 1.0, USD scaled by 1e18.
    function liquidationPrice(address user) external view returns (uint256) {
        Position storage p = positions[user];
        if (p.collateral == 0) return 0;
        return (p.debt * 10_000 * 1e18) / (p.collateral * LIQ_THRESHOLD_BPS);
    }

    /// @notice How far the price can fall before liquidation, in bps.
    function liquidationDistanceBps(address user) external view returns (uint256) {
        Position storage p = positions[user];
        if (p.debt == 0 || p.collateral == 0) return 10_000;
        uint256 price = oracle.getPrice();
        uint256 liqPrice = (p.debt * 10_000 * 1e18) / (p.collateral * LIQ_THRESHOLD_BPS);
        if (price <= liqPrice) return 0;
        return ((price - liqPrice) * 10_000) / price;
    }

    function getPosition(address user)
        external
        view
        returns (uint256 collateral, uint256 debt, uint256 spyReserve, uint256 fusdReserve)
    {
        Position storage p = positions[user];
        return (p.collateral, p.debt, p.spyReserve, p.fusdReserve);
    }
}
