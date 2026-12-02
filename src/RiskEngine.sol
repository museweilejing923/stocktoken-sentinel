// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SentinelVault} from "./SentinelVault.sol";
import {MockOracle} from "./MockOracle.sol";

/// @notice Keeper-side risk engine for tokenized-stock lending positions.
///
/// It watches three signals that generic lending keepers miss for Stock Tokens:
///  1. Health factor of the position.
///  2. Off-hours premium/discount of the Stock Token vs the underlying's last
///     close (a token trading 5% under the last close on a Sunday night is a
///     warning, even if a stale oracle still shows Friday's price).
///  3. Distance to the liquidation price.
///
/// When risk crosses a threshold, `checkAndProtect` (callable by any keeper)
/// emits an alert and, for critical positions, defends the user with their own
/// pre-funded reserve: first topping up collateral, then partially repaying
/// debt until the health factor reaches the target.
contract RiskEngine {
    SentinelVault public immutable vault;
    MockOracle public immutable oracle;
    address public owner;

    uint256 public hfWarn = 1.2e18; // alert below 1.20
    uint256 public hfCritical = 1.05e18; // auto-protect below 1.05
    uint256 public hfTarget = 1.3e18; // restore to 1.30 when protecting
    int256 public premiumWarnBps = 300; // alert at |premium| >= 3%
    int256 public premiumCriticalBps = 800; // critical at |premium| >= 8%

    enum Level {
        Safe,
        Warning,
        Critical
    }

    struct Risk {
        uint256 healthFactor;
        int256 premiumBps;
        uint256 liquidationDistanceBps;
        uint256 liquidationPrice;
        bool marketOpen;
        Level level;
    }

    event AlertRaised(
        address indexed user, Level level, uint256 healthFactor, int256 premiumBps, uint256 liquidationDistanceBps
    );
    event ProtectionExecuted(address indexed user, uint256 collateralToppedUp, uint256 debtRepaid, uint256 newHealthFactor);

    modifier onlyOwner() {
        require(msg.sender == owner, "not owner");
        _;
    }

    constructor(SentinelVault _vault, MockOracle _oracle) {
        vault = _vault;
        oracle = _oracle;
        owner = msg.sender;
    }

    function setThresholds(uint256 _hfWarn, uint256 _hfCritical, uint256 _hfTarget) external onlyOwner {
        hfWarn = _hfWarn;
        hfCritical = _hfCritical;
        hfTarget = _hfTarget;
    }

    function setPremiumThresholds(int256 _warnBps, int256 _criticalBps) external onlyOwner {
        premiumWarnBps = _warnBps;
        premiumCriticalBps = _criticalBps;
    }

    function getRisk(address user) public view returns (Risk memory r) {
        r.healthFactor = vault.healthFactor(user);
        r.premiumBps = oracle.premiumBps();
        r.liquidationDistanceBps = vault.liquidationDistanceBps(user);
        r.liquidationPrice = vault.liquidationPrice(user);
        r.marketOpen = oracle.marketOpen();
        r.level = _level(r.healthFactor, r.premiumBps);
    }

    function _level(uint256 hf, int256 premium) internal view returns (Level) {
        int256 absPremium = premium >= 0 ? premium : -premium;
        if (hf < hfCritical || absPremium >= premiumCriticalBps) return Level.Critical;
        if (hf < hfWarn || absPremium >= premiumWarnBps) return Level.Warning;
        return Level.Safe;
    }

    /// @notice Keeper entry point: evaluate a position, alert, and auto-protect
    /// critical positions using the user's own reserve.
    function checkAndProtect(address user) external returns (Risk memory r) {
        r = getRisk(user);
        if (r.level == Level.Safe) return r;

        emit AlertRaised(user, r.level, r.healthFactor, r.premiumBps, r.liquidationDistanceBps);

        if (r.healthFactor >= hfCritical) return r; // warning only; no spend yet

        (uint256 collateral, uint256 debt, uint256 spyReserve, uint256 fusdReserve) = vault.getPosition(user);
        if (debt == 0) return r;

        uint256 toppedUp = 0;
        uint256 repaid = 0;

        // Step 1: top up collateral from the SPY reserve, sized to reach hfTarget.
        if (spyReserve > 0) {
            uint256 needed = _collateralNeeded(collateral, debt);
            if (needed > 0) {
                toppedUp = vault.topUpCollateral(user, needed);
                collateral += toppedUp;
            }
        }

        // Step 2: if still below target, partially repay from the FUSD reserve.
        if (vault.healthFactor(user) < hfTarget && fusdReserve > 0) {
            uint256 repayNeeded = _repayNeeded(collateral, debt);
            if (repayNeeded > 0) {
                repaid = vault.repayFromReserve(user, repayNeeded);
            }
        }

        uint256 newHf = vault.healthFactor(user);
        emit ProtectionExecuted(user, toppedUp, repaid, newHf);
        r.healthFactor = newHf;
        r.level = _level(newHf, r.premiumBps);
    }

    /// @notice Extra collateral needed for HF to reach hfTarget.
    function _collateralNeeded(uint256 collateral, uint256 debt) internal view returns (uint256) {
        // target collateral = ceil(hfTarget * 10000 * debt / (price * threshold))
        uint256 denom = oracle.getPrice() * vault.LIQ_THRESHOLD_BPS();
        uint256 target = (hfTarget * 10_000 * debt + denom - 1) / denom;
        return target > collateral ? target - collateral : 0;
    }

    /// @notice Repayment needed for HF to reach hfTarget at current collateral.
    function _repayNeeded(uint256 collateral, uint256 debt) internal view returns (uint256) {
        // max debt at target = collateral * price * threshold / (10000 * hfTarget)
        uint256 maxDebt = (collateral * oracle.getPrice() * vault.LIQ_THRESHOLD_BPS()) / (10_000 * hfTarget);
        return debt > maxDebt ? debt - maxDebt : 0;
    }
}
