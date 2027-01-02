# Sealed Post-Freeze Protocol Pool & Public Random Draw Specification

> **Classification:** Self-implemented, randomly drawn (not an independent third-party benchmark). The pre-committed pool and post-tag public random draw establish that the 3 target protocols and the blind mutation seed were **not cherry-picked** after freezing the RTL and verification suite.

## Freeze Rules

1. **Frozen RTL (`src/`):** No edits to `src/*.v` are permitted during the sealed protocol round. All 3 drawn protocols must be implemented strictly as `.mtr` firmware + host CSR configuration.
2. **Frozen Verification Suite (Mutation):** No new mutation-killer testbenches are added after tag `sealed-freeze-v1`.
3. **Public Randomness Source:** The first Bitcoin mainnet block mined strictly **after** the GitHub push timestamp of tag `sealed-freeze-v1`.
4. **Honest Outcome Policy:** Every drawn protocol's result—including partial implementations, workarounds, or outright failures—will be published in `docs/SEALED_ROUND_RESULTS.md`.

## Pre-Committed 10-Protocol Candidate Pool (Ordered)

| # | Protocol | Physical Layer / Framing Target | Upstream `sigrok-cli` Decoder |
|---|---|---|---|
| 1 | **LIN** | LIN 2.x 19.2 kbps: 13-bit break + `0x55` sync + protected PID + data + enhanced checksum | `lin` |
| 2 | **DMX512** | 250 kbps 8N2: >=88 us break + >=8 us MAB + start code `0x00` + channel slots | `dmx512` |
| 3 | **I2S** | Synchronous 3-wire (`BCLK`, `WS`/`LRCLK`, `SD`): 16-bit stereo L/R audio frames | `i2s` |
| 4 | **SENT** | SAE J2716 single-wire nibble-encoded pulse widths (sync 56 ticks + status + 6 data nibbles + CRC-4) | None (reference BFM + TAPE VCD) |
| 5 | **MDIO** | IEEE 802.3 Clause 22 (`MDC`, bidirectional `MDIO`): 32-bit preamble + `ST=01` + `OP` + PHY/REG + TA + 16-bit data | `mdio` |
| 6 | **Modbus-RTU** | UART 8N1/8E1 frame + `>=3.5`-char silent framing + CRC-16/Modbus (`poly=0x8005` reflected) | `modbus` |
| 7 | **HDLC** | Synchronous NRZ/NRZI `0x7E` flag + 5-ones bit stuffing + payload + CRC-16/CCITT + `0x7E` flag | None (reference BFM + TAPE VCD) |
| 8 | **RC5** | Philips RC-5 36 kHz carrier Manchester-encoded 14-bit IR frame (`2` start + toggle + 5-bit addr + 6-bit cmd) | `ir_rc5` |
| 9 | **DShot** | DShot150/300/600 16-bit PWM-duty digital ESC frame (11-bit throttle + 1-bit telemetry + 4-bit XOR CRC) | None (reference BFM + TAPE VCD) |
| 10 | **SMBus** | 100 kHz open-drain 2-wire (`SCL`/`SDA`) Write-Byte with PEC (`CRC-8`, `poly=0x07`) | `i2c` (+ PEC CRC-8 check) |

## Deterministic Draw Command

```bash
python3 tools/sealed_draw.py <64-hex-char-bitcoin-block-hash> --height <block-height> --block-time <utc-iso>
```

## Recorded Public Draw (Bitcoin Mainnet Block `982303`)

- **Block Explorer:** [`mempool.space/block/982303`](https://mempool.space/block/000000000000000000003a85c2684522ff93ce27d881729290830108a29818e5)
- **Block Hash:** `000000000000000000003a85c2684522ff93ce27d881729290830108a29818e5`
- **Block Time (UTC):** `2026-12-30T12:15:21Z` (strictly after `sealed-freeze-v1` tag creation `2026-12-30T11:57:37Z`)
- **Drawn Output:** See [`docs/sealed_draw.json`](sealed_draw.json) and [`docs/SEALED_ROUND_RESULTS.md`](SEALED_ROUND_RESULTS.md).
