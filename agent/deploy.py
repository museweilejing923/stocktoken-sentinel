"""Deploy StockToken Sentinel and write deployment.json.

Works against any EVM RPC. For Robinhood Chain testnet:
  SENTINEL_RPC=https://rpc.testnet.chain.robinhood.com .venv/bin/python agent/deploy.py
The deployer key is read from ~/.robinhood-testnet/deployer.json (testnet only).
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import (  # noqa: E402
    DEFAULT_RPC,
    call_contract,
    connect,
    deploy_contract,
    deployment_path,
    load_key,
)
from eth_account import Account  # noqa: E402

SPY_PRICE = 700 * 10**18


def main():
    w3 = connect()
    address, pk = load_key()
    account = Account.from_key(pk)
    assert account.address == address
    chain_id = w3.eth.chain_id
    balance = w3.eth.get_balance(address)
    print(f"RPC {DEFAULT_RPC} chain {chain_id}")
    print(f"deployer {address} balance {balance / 1e18:.6f} ETH")
    if balance == 0:
        raise SystemExit("deployer has no ETH on this network; fund it first")

    spy, h1 = deploy_contract(w3, account, "MockSPY")
    fusd, h2 = deploy_contract(w3, account, "MockFUSD")
    oracle, h3 = deploy_contract(w3, account, "MockOracle", SPY_PRICE)
    vault, h4 = deploy_contract(w3, account, "SentinelVault", spy.address, fusd.address, oracle.address)
    engine, h5 = deploy_contract(w3, account, "RiskEngine", vault.address, oracle.address)
    h6, _ = call_contract(w3, account, vault.functions.setRiskEngine(engine.address))
    h7, _ = call_contract(w3, account, fusd.functions.mint(vault.address, 1_000_000 * 10**18))

    deployment = {
        "network": "robinhood-testnet" if chain_id == 46630 else f"chain-{chain_id}",
        "chain_id": chain_id,
        "rpc": DEFAULT_RPC,
        "explorer": "https://explorer.testnet.chain.robinhood.com" if chain_id == 46630 else "",
        "deployer": address,
        "contracts": {
            "MockSPY": spy.address,
            "MockFUSD": fusd.address,
            "MockOracle": oracle.address,
            "SentinelVault": vault.address,
            "RiskEngine": engine.address,
        },
        "deploy_txs": {
            "MockSPY": h1,
            "MockFUSD": h2,
            "MockOracle": h3,
            "SentinelVault": h4,
            "RiskEngine": h5,
            "setRiskEngine": h6,
            "seedLiquidity": h7,
        },
    }
    with open(deployment_path(), "w") as f:
        json.dump(deployment, f, indent=2)
    print(json.dumps(deployment, indent=2))
    print(f"wrote {deployment_path()}")


if __name__ == "__main__":
    main()
