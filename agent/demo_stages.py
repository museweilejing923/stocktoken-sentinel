"""Staged demo for screenshots: run stage 1, 2, 3 in sequence.

Stage 1: faucet -> deposit 100 SPY -> borrow 49,000 FUSD -> fund reserve.
Stage 2: simulate off-hours drop to $630 (position turns CRITICAL).
Stage 3: keeper protection (checkAndProtect) restores HF to 1.30.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import call_contract, connect, get_contract, load_deployment, load_key  # noqa: E402
from eth_account import Account  # noqa: E402

E18 = 10**18


def main():
    stage = sys.argv[1]
    w3 = connect()
    c = load_deployment()["contracts"]
    address, pk = load_key()
    account = Account.from_key(pk)
    spy = get_contract(w3, "MockSPY", c["MockSPY"])
    fusd = get_contract(w3, "MockFUSD", c["MockFUSD"])
    oracle = get_contract(w3, "MockOracle", c["MockOracle"])
    vault = get_contract(w3, "SentinelVault", c["SentinelVault"])
    engine = get_contract(w3, "RiskEngine", c["RiskEngine"])

    def step(name, fn):
        h, _ = call_contract(w3, account, fn)
        print(name, h)

    if stage == "1":
        step("spy_faucet", spy.functions.faucet())
        step("fusd_faucet", fusd.functions.faucet())
        step("spy_approve", spy.functions.approve(vault.address, 2**256 - 1))
        step("fusd_approve", fusd.functions.approve(vault.address, 2**256 - 1))
        step("deposit", vault.functions.deposit(100 * E18))
        step("borrow", vault.functions.borrow(49_000 * E18))
        step("fund_reserve", vault.functions.fundReserve(50 * E18, 20_000 * E18))
    elif stage == "2":
        step("simulate_off_hours", oracle.functions.simulateOffHours(630 * E18))
    elif stage == "3":
        step("check_and_protect", engine.functions.checkAndProtect(address))
    else:
        raise SystemExit("stage must be 1, 2 or 3")
    print("HF:", vault.functions.healthFactor(address).call() / E18)


if __name__ == "__main__":
    main()
