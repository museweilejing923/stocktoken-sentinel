"""StockToken Sentinel agent: watches tokenized-stock lending positions.

Polls the RiskEngine on Robinhood Chain testnet, logs a decision record for
every position it watches, serves a JSON API for the dashboard, and (with
--keeper) submits RiskEngine.checkAndProtect when a position turns critical.

Usage:
  .venv/bin/python agent/sentinel_agent.py                 # watch + API on :8787
  .venv/bin/python agent/sentinel_agent.py --keeper        # also send protection txs
  .venv/bin/python agent/sentinel_agent.py --once          # single pass, print JSON

Environment:
  SENTINEL_RPC        RPC URL (default https://rpc.testnet.chain.robinhood.com)
  SENTINEL_KEY_FILE   testnet key file for keeper mode
  SENTINEL_WATCH      comma-separated addresses to watch (default: deployer)
  SENTINEL_PORT       API port (default 8787)
"""
import argparse
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from threading import Thread

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import call_contract, connect, get_contract, load_deployment, load_key  # noqa: E402
from eth_account import Account  # noqa: E402

E18 = 10**18
LEVELS = ["SAFE", "WARNING", "CRITICAL"]
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

STATE = {"updated_at": None, "network": None, "positions": [], "events": []}


def evaluate(engine, vault, oracle, user):
    hf, premium, liq_dist, liq_price, market_open, level = engine.functions.getRisk(user).call()
    collateral, debt, spy_reserve, fusd_reserve = vault.functions.getPosition(user).call()
    price = oracle.functions.getPrice().call()
    last_close = oracle.functions.lastClose().call()
    hf_float = hf / E18 if hf < 10**30 else None
    if level == 2 and hf_float is not None and hf_float < 1.05:
        decision = "PROTECT: health factor critical, spend reserve to restore HF to 1.30"
    elif level == 2:
        decision = "ALERT: critical off-hours premium/discount, notify owner, no reserve spend yet"
    elif level == 1:
        decision = "ALERT: warning threshold crossed, notify owner"
    else:
        decision = "HOLD: position within safe bounds"
    return {
        "user": user,
        "collateral_spy": collateral / E18,
        "debt_fusd": debt / E18,
        "spy_reserve": spy_reserve / E18,
        "fusd_reserve": fusd_reserve / E18,
        "health_factor": hf_float,
        "premium_bps": premium,
        "liquidation_distance_bps": liq_dist,
        "liquidation_price_usd": liq_price / E18,
        "spy_price_usd": price / E18,
        "last_close_usd": last_close / E18,
        "market_open": market_open,
        "level": LEVELS[level],
        "decision": decision,
    }


def fetch_events(w3, engine, from_block):
    events = []
    for name in ("AlertRaised", "ProtectionExecuted"):
        ev = getattr(engine.events, name)
        for log in ev.get_logs(from_block=from_block, to_block="latest"):
            item = {"event": name, "block": log.blockNumber, "tx": log.transactionHash.hex()}
            for k, v in log.args.items():
                item[k] = v / E18 if isinstance(v, int) and v > 10**15 else v
            events.append(item)
    return sorted(events, key=lambda e: e["block"])


def run_once(w3, deployment, watch, keeper_account=None):
    c = deployment["contracts"]
    vault = get_contract(w3, "SentinelVault", c["SentinelVault"])
    oracle = get_contract(w3, "MockOracle", c["MockOracle"])
    engine = get_contract(w3, "RiskEngine", c["RiskEngine"])

    positions = []
    for user in watch:
        pos = evaluate(engine, vault, oracle, user)
        if keeper_account is not None and pos["level"] == "CRITICAL":
            tx_hash, _ = call_contract(w3, keeper_account, engine.functions.checkAndProtect(user))
            pos["protection_tx"] = tx_hash
            pos["after"] = evaluate(engine, vault, oracle, user)
        positions.append(pos)

    latest = w3.eth.block_number
    events = fetch_events(w3, engine, max(0, latest - 5000))
    STATE.update(
        {
            "updated_at": int(time.time()),
            "network": deployment["network"],
            "chain_id": deployment["chain_id"],
            "contracts": c,
            "positions": positions,
            "events": events[-50:],
        }
    )
    log_path = os.path.join(ROOT, "logs", "decisions.jsonl")
    os.makedirs(os.path.dirname(log_path), exist_ok=True)
    with open(log_path, "a") as f:
        f.write(json.dumps({"ts": STATE["updated_at"], "positions": positions}) + "\n")
    return STATE


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in ("/api/status", "/api/events", "/"):
            body = json.dumps(STATE, indent=2).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, *args):
        pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--keeper", action="store_true", help="send checkAndProtect txs for critical positions")
    parser.add_argument("--once", action="store_true", help="single evaluation pass, print JSON and exit")
    parser.add_argument("--interval", type=int, default=15, help="poll interval seconds")
    args = parser.parse_args()

    deployment = load_deployment()
    w3 = connect()
    address, pk = load_key()
    watch = [a.strip() for a in os.environ.get("SENTINEL_WATCH", address).split(",") if a.strip()]
    keeper_account = Account.from_key(pk) if args.keeper else None

    if args.once:
        print(json.dumps(run_once(w3, deployment, watch, keeper_account), indent=2))
        return

    port = int(os.environ.get("SENTINEL_PORT", "8787"))
    server = HTTPServer(("127.0.0.1", port), Handler)
    Thread(target=server.serve_forever, daemon=True).start()
    print(f"sentinel agent watching {watch} on {deployment['network']}, API http://127.0.0.1:{port}/api/status")
    while True:
        try:
            state = run_once(w3, deployment, watch, keeper_account)
            for p in state["positions"]:
                print(f"[{p['level']}] {p['user'][:10]} HF={p['health_factor']} premium={p['premium_bps']}bps -> {p['decision']}")
        except Exception as exc:  # keep the watcher alive across RPC hiccups
            print(f"poll error: {exc}", file=sys.stderr)
        time.sleep(args.interval)


if __name__ == "__main__":
    main()
