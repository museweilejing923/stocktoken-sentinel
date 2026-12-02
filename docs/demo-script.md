# StockToken Sentinel — 2-Minute Demo Script

Audience: Arbitrum Mentorship reviewers / Demo Day investors.
Setup: dashboard open (http://127.0.0.1:8899), agent running with `--keeper`,
terminal ready with `agent/demo_stages.py`. All amounts are testnet mocks.

## 0:00–0:25 — The problem

> "Stock Tokens trade 24/7 on Robinhood Chain. The US stock market doesn't.
> On a Sunday night, a tokenized SPY position can drift 5–10% below Friday's
> close — and a lending position that looked safe on Friday can be liquidated
> before Monday's open. Generic keepers only watch the health factor.
> Sentinel watches the drift itself."

Show dashboard stage 1: 100 mSPY collateral, 49,000 mFUSD debt at $700,
health factor 1.14, liquidation price $612.50, premium 0%.

## 0:25–0:50 — The setup

> "The position owner pre-funds a protection reserve: 50 SPY for collateral
> top-ups, 20,000 FUSD for partial repayments. Only the RiskEngine can spend
> it, and only to defend this same position — it can never withdraw anywhere
> else."

Point at the reserve card. Note the agent decision line: WARNING (HF 1.14 is
below the 1.20 warning threshold at max LTV).

## 0:50–1:20 — The shock

Run stage 2 (off-hours simulation). Dashboard refreshes:

> "Markets close for the weekend. The SPY token keeps trading and falls to
> $630 — 10% under the last close. Health factor drops to 1.03, liquidation
> distance shrinks to 2.8%. Sentinel flags CRITICAL on two signals at once:
> health factor and off-hours discount."

Point at the premium gauge (−10.00%) and the CRITICAL badge.

## 1:20–1:50 — The protection

Run stage 3 (keeper protection). Dashboard refreshes:

> "The agent acts. It tops up 26.39 SPY from the reserve — exactly enough to
> restore the health factor to 1.30. Liquidation distance goes from 2.8% back
> to 23%. If the SPY reserve runs short, it falls back to partial repayment
> from the FUSD reserve. Every action is an onchain event in the feed."

Point at `AlertRaised` and `ProtectionExecuted` in the event feed.

## 1:50–2:00 — Close

> "Sentinel is the risk layer tokenized-stock lending needs: off-hours aware,
> reserve-backed, keeper-executed. Prototype is live on testnet today; mainnet
> with real Stock Tokens and USDG is our 6-month target."

## Commands (for the presenter)

```bash
SENTINEL_RPC=https://rpc.testnet.chain.robinhood.com .venv/bin/python agent/demo_stages.py 1
SENTINEL_RPC=https://rpc.testnet.chain.robinhood.com .venv/bin/python agent/demo_stages.py 2
SENTINEL_RPC=https://rpc.testnet.chain.robinhood.com .venv/bin/python agent/demo_stages.py 3
```
