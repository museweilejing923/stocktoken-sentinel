"""End-to-end demo of StockToken Sentinel.

Flow: claim faucet tokens -> deposit SPY collateral -> borrow FUSD ->
fund protection reserve -> simulate an off-hours price drop (SPY token
falls 10% below the last close while US markets are closed) -> the agent
detects critical risk -> keeper calls RiskEngine.checkAndProtect ->
reserve tops up collateral and health factor is restored.

Writes every transaction hash to demo-output.json.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import call_contract, connect, fmt, get_contract, load_deployment, load_key  # noqa: E402
from eth_account import Account  # noqa: E402

E18 = 10**18
LEVELS = ["SAFE", "WARNING", "CRITICAL"]


def risk_snapshot(engine, user):
    hf, premium, liq_dist, liq_price, market_open, level = engine.functions.getRisk(user).call()
    return {
        "health_factor": hf / E18 if hf < 10**30 else None,
        "premium_bps": premium,
        "liquidation_distance_bps": liq_dist,
        "liquidation_price_usd": liq_price / E18,
        "market_open": market_open,
        "level": LEVELS[level],
    }


def main():
    w3 = connect()
    deployment = load_deployment()
    c = deployment["contracts"]
    address, pk = load_key()
    account = Account.from_key(pk)

    spy = get_contract(w3, "MockSPY", c["MockSPY"])
    fusd = get_contract(w3, "MockFUSD", c["MockFUSD"])
    oracle = get_contract(w3, "MockOracle", c["MockOracle"])
    vault = get_contract(w3, "SentinelVault", c["SentinelVault"])
    engine = get_contract(w3, "RiskEngine", c["RiskEngine"])

    txs = {}
    log = []

    def step(name, fn):
        tx_hash, _ = call_contract(w3, account, fn)
        txs[name] = tx_hash
        print(f"[{name}] {tx_hash}")
        return tx_hash

    print("== 1. claim faucet tokens ==")
    step("spy_faucet", spy.functions.faucet())
    step("fusd_faucet", fusd.functions.faucet())
    print(f"mSPY {fmt(spy.functions.balanceOf(address).call())}, mFUSD {fmt(fusd.functions.balanceOf(address).call())}")

    print("== 2. approve + deposit 100 SPY collateral ==")
    step("spy_approve", spy.functions.approve(vault.address, 2**256 - 1))
    step("fusd_approve", fusd.functions.approve(vault.address, 2**256 - 1))
    step("deposit", vault.functions.deposit(100 * E18))

    print("== 3. borrow 49,000 FUSD (70% LTV) ==")
    step("borrow", vault.functions.borrow(49_000 * E18))

    print("== 4. fund protection reserve: 50 SPY + 20,000 FUSD ==")
    step("fund_reserve", vault.functions.fundReserve(50 * E18, 20_000 * E18))

    before = risk_snapshot(engine, address)
    print(f"risk before shock: {before}")
    log.append({"stage": "before_shock", "risk": before})

    print("== 5. simulate off-hours drop: SPY token $700 -> $630 (-10% vs last close) ==")
    step("simulate_off_hours", oracle.functions.simulateOffHours(630 * E18))
    shocked = risk_snapshot(engine, address)
    print(f"risk after shock: {shocked}")
    log.append({"stage": "after_shock", "risk": shocked})

    print("== 6. agent decision: CRITICAL -> keeper protection ==")
    step("check_and_protect", engine.functions.checkAndProtect(address))
    after = risk_snapshot(engine, address)
    print(f"risk after protection: {after}")
    log.append({"stage": "after_protection", "risk": after})

    collateral, debt, spy_reserve, fusd_reserve = vault.functions.getPosition(address).call()
    position = {
        "collateral_spy": collateral / E18,
        "debt_fusd": debt / E18,
        "spy_reserve": spy_reserve / E18,
        "fusd_reserve": fusd_reserve / E18,
    }
    print(f"final position: {position}")

    out = {
        "network": deployment["network"],
        "chain_id": deployment["chain_id"],
        "user": address,
        "contracts": c,
        "txs": txs,
        "timeline": log,
        "final_position": position,
    }
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "demo-output.json")
    with open(path, "w") as f:
        json.dump(out, f, indent=2)
    print(f"wrote {path}")


if __name__ == "__main__":
    main()
