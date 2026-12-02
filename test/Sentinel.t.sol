// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {MockSPY} from "../src/MockSPY.sol";
import {MockFUSD} from "../src/MockFUSD.sol";
import {MockOracle} from "../src/MockOracle.sol";
import {SentinelVault} from "../src/SentinelVault.sol";
import {RiskEngine} from "../src/RiskEngine.sol";

contract SentinelTest is Test {
    MockSPY spy;
    MockFUSD fusd;
    MockOracle oracle;
    SentinelVault vault;
    RiskEngine engine;

    address alice = makeAddr("alice");
    address keeper = makeAddr("keeper");

    uint256 constant SPY_PRICE = 700 ether; // $700

    function setUp() public {
        spy = new MockSPY();
        fusd = new MockFUSD();
        oracle = new MockOracle(SPY_PRICE);
        vault = new SentinelVault(spy, fusd, oracle);
        engine = new RiskEngine(vault, oracle);
        vault.setRiskEngine(address(engine));

        // Seed vault liquidity and Alice's balances.
        fusd.mint(address(vault), 1_000_000 ether);
        spy.mint(alice, 1_000 ether);
        fusd.mint(alice, 100_000 ether);

        vm.startPrank(alice);
        spy.approve(address(vault), type(uint256).max);
        fusd.approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }

    function _openPosition(uint256 collateral, uint256 borrowAmount) internal {
        vm.startPrank(alice);
        vault.deposit(collateral);
        vault.borrow(borrowAmount);
        vm.stopPrank();
    }

    // --- health factor ---

    function test_HealthFactorMath() public {
        // 100 SPY @ $700 = $70,000 collateral; borrow $49,000 (70% LTV).
        _openPosition(100 ether, 49_000 ether);
        // HF = 70000 * 0.8 / 49000 = 1.142857...
        assertApproxEqAbs(vault.healthFactor(alice), 1.142857e18, 1e12);
        // Liquidation price = 49000 / (100 * 0.8) = $612.50
        assertEq(vault.liquidationPrice(alice), 612.5 ether);
        // Distance = (700 - 612.5) / 700 = 12.5%
        assertEq(vault.liquidationDistanceBps(alice), 1_250);
    }

    function test_BorrowBeyondLtvReverts() public {
        vm.startPrank(alice);
        vault.deposit(100 ether);
        vm.expectRevert(bytes("exceeds LTV"));
        vault.borrow(49_001 ether);
        vm.stopPrank();
    }

    function test_NoDebtHealthFactorIsMax() public {
        vm.prank(alice);
        vault.deposit(10 ether);
        assertEq(vault.healthFactor(alice), type(uint256).max);
        assertEq(vault.liquidationDistanceBps(alice), 10_000);
    }

    // --- premium ---

    function test_PremiumBps() public {
        assertEq(oracle.premiumBps(), 0);
        oracle.simulateOffHours(735 ether); // +5% vs $700 close
        assertEq(oracle.premiumBps(), 500);
        assertFalse(oracle.marketOpen());
        oracle.simulateOffHours(644 ether); // -8% vs $700 close
        assertEq(oracle.premiumBps(), -800);
    }

    function test_PremiumTriggersWarningWithoutSpendingReserve() public {
        _openPosition(100 ether, 20_000 ether); // HF = 2.8, safe on HF alone
        vm.prank(alice);
        vault.fundReserve(10 ether, 5_000 ether);

        oracle.simulateOffHours(721 ether); // +3% premium -> warning
        RiskEngine.Risk memory r = engine.getRisk(alice);
        assertEq(uint256(r.level), uint256(RiskEngine.Level.Warning));

        vm.prank(keeper);
        engine.checkAndProtect(alice);
        // Warning must not spend the reserve.
        (, , uint256 spyReserve, uint256 fusdReserve) = vault.getPosition(alice);
        assertEq(spyReserve, 10 ether);
        assertEq(fusdReserve, 5_000 ether);
    }

    // --- protection ---

    function test_ProtectionTopsUpCollateralAndRestoresHealth() public {
        _openPosition(100 ether, 49_000 ether);
        vm.prank(alice);
        vault.fundReserve(50 ether, 20_000 ether);

        // Off-hours crash: SPY token drops to $630 (-10% vs close).
        oracle.simulateOffHours(630 ether);
        // HF = 100*630*0.8/49000 = 1.0286 -> critical (< 1.05)
        assertApproxEqAbs(vault.healthFactor(alice), 1.028571e18, 1e12);

        vm.prank(keeper);
        RiskEngine.Risk memory r = engine.checkAndProtect(alice);

        // Collateral needed for HF 1.3: 1.3*49000/(630*0.8) = 126.39 SPY -> top up ~26.39
        (uint256 collateral, uint256 debt, uint256 spyReserve, ) = vault.getPosition(alice);
        assertApproxEqAbs(collateral, 126.388888e18, 1e15);
        assertEq(debt, 49_000 ether); // top-up alone was enough; no repayment
        assertApproxEqAbs(spyReserve, 23.611111e18, 1e15);
        assertApproxEqAbs(r.healthFactor, 1.3e18, 1e12);
        assertEq(uint256(r.level), uint256(RiskEngine.Level.Critical)); // premium still -10%
    }

    function test_ProtectionFallsBackToPartialRepay() public {
        _openPosition(100 ether, 49_000 ether);
        vm.prank(alice);
        vault.fundReserve(5 ether, 20_000 ether); // small SPY reserve

        oracle.simulateOffHours(630 ether);

        vm.prank(keeper);
        engine.checkAndProtect(alice);

        (uint256 collateral, uint256 debt, uint256 spyReserve, uint256 fusdReserve) = vault.getPosition(alice);
        assertEq(collateral, 105 ether); // all 5 SPY reserve used
        assertEq(spyReserve, 0);
        // After top-up HF = 105*630*0.8/49000 = 1.08. Repay to reach 1.3:
        // maxDebt = 105*630*0.8/1.3 = 40,707.69 -> repay 8,292.31
        assertApproxEqAbs(debt, 40_707.692307e18, 1e15);
        assertApproxEqAbs(fusdReserve, 11_707.692307e18, 1e15);
        assertApproxEqAbs(vault.healthFactor(alice), 1.3e18, 1e12);
    }

    function test_ProtectionWithEmptyReserveOnlyAlerts() public {
        _openPosition(100 ether, 49_000 ether);
        oracle.simulateOffHours(630 ether);

        vm.expectEmit(true, false, false, true, address(engine));
        emit RiskEngine.AlertRaised(alice, RiskEngine.Level.Critical, vault.healthFactor(alice), -1000, 277);
        vm.prank(keeper);
        engine.checkAndProtect(alice);

        // Nothing to spend: position unchanged.
        (uint256 collateral, uint256 debt, , ) = vault.getPosition(alice);
        assertEq(collateral, 100 ether);
        assertEq(debt, 49_000 ether);
    }

    // --- liquidation ---

    function test_LiquidationWhenUnprotected() public {
        _openPosition(100 ether, 49_000 ether);
        oracle.setPrice(600 ether); // HF = 100*600*0.8/49000 = 0.9796 < 1

        address liquidator = makeAddr("liquidator");
        fusd.mint(liquidator, 100_000 ether);
        vm.startPrank(liquidator);
        fusd.approve(address(vault), type(uint256).max);
        vault.liquidate(alice);
        vm.stopPrank();

        (uint256 collateral, uint256 debt, , ) = vault.getPosition(alice);
        assertEq(debt, 0);
        // Seized = 49000 * 1.05 / 600 = 85.75 SPY
        assertEq(collateral, 14.25 ether);
        assertEq(spy.balanceOf(liquidator), 85.75 ether);
    }

    function test_OnlyRiskEngineCanSpendReserve() public {
        _openPosition(100 ether, 49_000 ether);
        vm.prank(alice);
        vault.fundReserve(10 ether, 5_000 ether);

        vm.expectRevert(bytes("not risk engine"));
        vault.topUpCollateral(alice, 1 ether);
        vm.expectRevert(bytes("not risk engine"));
        vault.repayFromReserve(alice, 1 ether);
    }

    function test_Faucets() public {
        address bob = makeAddr("bob");
        vm.startPrank(bob);
        spy.faucet();
        fusd.faucet();
        vm.stopPrank();
        assertEq(spy.balanceOf(bob), 1_000 ether);
        assertEq(fusd.balanceOf(bob), 10_000 ether);
    }
}
