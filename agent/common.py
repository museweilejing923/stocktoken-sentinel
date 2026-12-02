"""Shared helpers for StockToken Sentinel agent scripts."""
import json
import os

from web3 import Web3

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_RPC = os.environ.get("SENTINEL_RPC", "https://rpc.testnet.chain.robinhood.com")
KEY_FILE = os.environ.get(
    "SENTINEL_KEY_FILE", os.path.expanduser("~/.robinhood-testnet/deployer.json")
)


def load_key(path=KEY_FILE):
    with open(path) as f:
        data = json.load(f)
    return data["address"], data["private_key"]


def artifact(name):
    path = os.path.join(ROOT, "out", f"{name}.sol", f"{name}.json")
    with open(path) as f:
        data = json.load(f)
    return data["abi"], data["bytecode"]["object"]


def connect(rpc=DEFAULT_RPC):
    w3 = Web3(Web3.HTTPProvider(rpc, request_kwargs={"timeout": 30}))
    if not w3.is_connected():
        raise RuntimeError(f"cannot connect to {rpc}")
    return w3


def send(w3, account, tx):
    tx.setdefault("from", account.address)
    tx.setdefault("nonce", w3.eth.get_transaction_count(account.address))
    # Force legacy (type-0) transactions: works on anvil and Orbit testnets alike.
    tx.pop("maxFeePerGas", None)
    tx.pop("maxPriorityFeePerGas", None)
    tx.pop("type", None)
    tx["gasPrice"] = w3.eth.gas_price
    if "gas" not in tx:
        tx["gas"] = int(w3.eth.estimate_gas(tx) * 1.3)
    signed = account.sign_transaction(tx)
    tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
    receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=180)
    if receipt.status != 1:
        raise RuntimeError(f"tx reverted: {tx_hash.hex()}")
    return tx_hash.hex(), receipt


def call_contract(w3, account, contract_fn):
    return send(w3, account, contract_fn.build_transaction({"from": account.address}))


def deploy_contract(w3, account, name, *args):
    abi, bytecode = artifact(name)
    contract = w3.eth.contract(abi=abi, bytecode=bytecode)
    tx_hash, receipt = send(
        w3, account, contract.constructor(*args).build_transaction({"from": account.address})
    )
    return w3.eth.contract(address=receipt.contractAddress, abi=abi), tx_hash


def get_contract(w3, name, address):
    abi, _ = artifact(name)
    return w3.eth.contract(address=Web3.to_checksum_address(address), abi=abi)


def deployment_path():
    return os.path.join(ROOT, "deployment.json")


def load_deployment():
    with open(deployment_path()) as f:
        return json.load(f)


def fmt(amount_wei, digits=2):
    return f"{amount_wei / 1e18:,.{digits}f}"
