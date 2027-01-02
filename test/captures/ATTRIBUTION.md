# Real-Device Third-Party Capture Attribution

All four `.sr` captures in this directory are unmodified logic-analyzer captures from the upstream
[sigrokproject/sigrok-dumps](https://github.com/sigrokproject/sigrok-dumps) repository (published under GPLv2+ / CC0 per upstream capture directories), vendored here (~15.6 KiB total) so `python3 tools/run_real_captures.py` runs offline in CI and GitHub Codespaces:

| Local File | Upstream `sigrok-dumps` Path | Real Physical Hardware | Capture Rate |
|---|---|---|---|
| `uart_stm32_115200.sr` | `uart/hello_world/8n1/hello_world_8n1_115200.sr` | Olimex STM32 (UART 115,200 8N1 TX) | 1 MHz |
| `can_mcp2515_125k.sr` | `can/microchip_mcp2515dm-bm/mcp2515dm-bm-125kbits_msg_222_5bytes.sr` | Microchip MCP2515DM-BM CAN Demo Board (`CAN_RX`, 125 kbps) | 4 MHz |
| `spi_adxl345_m3.sr` | `spi/adxl345/adxl345_axis.sr` | Analog Devices ADXL345 Accelerometer (SPI Mode 3, ADALM2000) | 2 MHz |
| `i2c_fx2lp_at24c128.sr` | `i2c/eeprom_24xx/atmel_at24c128/lcsoft-mini-board-fx2-init.sr` | Cypress FX2LP + Atmel AT24C128 I2C EEPROM boot | 8 MHz |
