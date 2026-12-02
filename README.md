# StockToken Sentinel

**An AI risk agent for tokenized-stock lending on Robinhood Chain.** It watches
Stock Token collateral positions around the clock — health factor, off-hours
premium/discount versus the underlying's last close, and distance to
liquidation — and defends positions automatically when risk crosses the line.

Stock Tokens trade 24/7; the US stock market does not. On a Sunday night a
tokenized SPY position can drift 5–10% away from Friday's close while a stale
oracle still shows Friday's price. Generic lending keepers watch only the
health factor. Sentinel watches the drift too, and acts before drift becomes
liquidation.

## What it does

- **SentinelVault** — deposit tokenized SPY collateral, borrow a dollar
  stablecoin (FUSD). 70% max LTV, 80% liquidation threshold, onchain health
  factor and liquidation price.
- **Protection reserve** — position owners pre-fund SPY (for collateral
  top-ups) and FUSD (for partial repayments). Only the RiskEngine can spend
  it, and only to defend that same position.
- **RiskEngine** — keeper-callable `checkAndProtect(user)`:
  - emits `AlertRaised` at warning thresholds (HF < 1.20 or |premium| ≥ 3%),
  - at critical thresholds (HF < 1.05 or |premium| ≥ 8%) tops up collateral
    from the reserve, then partially repays debt, restoring HF to 1.30,
  - emits `ProtectionExecuted` with exactly what was spent.
- **Sentinel agent** (Python) — polls the chain every 15s, computes a decision
  per position, logs it, serves a JSON API, and in keeper mode submits
  protection transactions itself.
- **Dashboard** — live health-factor gauge, off-hours premium gauge, reserve
  balances, and the alert/protection feed.

## Demo (2 minutes)

![Stage 1 — position opened at max LTV](docs/dashboard-stage1.png)
![Stage 2 — off-hours shock: SPY token −10% vs last close](docs/dashboard-stage2.png)
![Stage 3 — keeper protection restores HF to 1.30](docs/dashboard-stage3.png)

The scripted demo: borrow 49,000 FUSD against 100 SPY at $700 (HF 1.14) →
simulate an off-hours drop to $630 (HF 1.03, premium −1000 bps, CRITICAL) →
keeper protection tops up 26.39 SPY from the reserve (HF back to 1.30,
liquidation distance 2.8% → 23.1%). Full walkthrough: [docs/demo-script.md](docs/demo-script.md).

## Contracts

| Contract | Purpose |
|---|---|
| `MockSPY` | Mock tokenized SPY with faucet |
| `MockFUSD` | Mock dollar stablecoin with faucet |
| `MockOracle` | Onchain token price + underlying last close + market open/closed; `premiumBps()` |
| `SentinelVault` | Collateral, borrowing, health factor, reserves, liquidation |
| `RiskEngine` | Risk levels, alerts, automatic protection |

Deployment details (addresses + transaction hashes) live in
[`deployment.json`](deployment.json) and [`demo-output.json`](demo-output.json).

## Run it

Prerequisites: Foundry, Python 3.12+.

```bash
# contracts: build + test (11 tests)
forge install foundry-rs/forge-std --no-git   # first time only
forge test

# python env
python3 -m venv .venv && .venv/bin/pip install web3

# deploy to Robinhood Chain testnet (chain 46630)
# deployer key file: ~/.robinhood-testnet/deployer.json  {"address": ..., "private_key": ...}
SENTINEL_RPC=https://rpc.testnet.chain.robinhood.com .venv/bin/python agent/deploy.py

# end-to-end demo
SENTINEL_RPC=https://rpc.testnet.chain.robinhood.com .venv/bin/python agent/demo.py

# agent + dashboard
SENTINEL_RPC=https://rpc.testnet.chain.robinhood.com .venv/bin/python agent/sentinel_agent.py --keeper
python3 -m http.server 8899 --directory dashboard   # open http://127.0.0.1:8899
```

Local-only run: start `anvil`, point `SENTINEL_RPC=http://127.0.0.1:8545` and
`SENTINEL_KEY_FILE` at an anvil dev key, then run the same commands.

## Testnet deployment status

<!-- DEPLOYMENT_STATUS -->
Prototype verified end-to-end on a local anvil chain (deploy + demo + agent +
dashboard, all transaction hashes in `demo-output.json`). Testnet deployer:
`0x1Ae1d849d672597573e59f65C05348083b6E4C42` — fund it once from the
[Robinhood Chain testnet faucet](https://faucet.testnet.chain.robinhood.com)
(0.01 test ETH), then the one-command deploy above publishes the same
contracts to chain 46630 and rewrites `deployment.json` with live addresses.
<!-- /DEPLOYMENT_STATUS -->

## Roadmap to mainnet (6 months)

1. **Real price feeds** — Chainlink Stock Token feeds + last-close anchor from
   the token issuer's corporate-actions feed; staleness and deviation guards.
2. **Real collateral** — integrate live Stock Tokens and USDG on Robinhood
   Chain mainnet; per-asset LTV/threshold calibration from off-hours drift data.
3. **Agent hardening** — keeper network integration, MEV-aware execution,
   multi-position portfolio risk (correlated equity drawdowns), alert channels
   (Telegram/X) for position owners.
4. **Audit + mainnet launch** — external audit of vault/engine, guarded launch
   with capped TVL, then open keeper participation.

## Safety notes

Testnet prototype with mock tokens. No real assets, no mainnet keys. The
reserve model is deliberately conservative: the engine can only move a user's
own reserve into that user's own position — it cannot withdraw to any other
address.
