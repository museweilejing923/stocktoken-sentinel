// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {MockSPY} from "../src/MockSPY.sol";
import {MockFUSD} from "../src/MockFUSD.sol";
import {MockOracle} from "../src/MockOracle.sol";
import {SentinelVault} from "../src/SentinelVault.sol";
import {RiskEngine} from "../src/RiskEngine.sol";

/// @notice Deploy StockToken Sentinel to Robinhood Chain testnet (chain 46630).
/// Usage:
///   DEPLOYER_PRIVATE_KEY=0x... forge script script/Deploy.s.sol \
///     --rpc-url robinhood_testnet --broadcast
contract Deploy is Script {
    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        vm.startBroadcast(pk);

        MockSPY spy = new MockSPY();
        MockFUSD fusd = new MockFUSD();
        MockOracle oracle = new MockOracle(700 ether); // SPY at $700
        SentinelVault vault = new SentinelVault(spy, fusd, oracle);
        RiskEngine engine = new RiskEngine(vault, oracle);
        vault.setRiskEngine(address(engine));

        // Seed demo liquidity so borrowing works immediately.
        fusd.mint(address(vault), 1_000_000 ether);

        vm.stopBroadcast();

        console.log("MockSPY       ", address(spy));
        console.log("MockFUSD      ", address(fusd));
        console.log("MockOracle    ", address(oracle));
        console.log("SentinelVault ", address(vault));
        console.log("RiskEngine    ", address(engine));
    }
}
