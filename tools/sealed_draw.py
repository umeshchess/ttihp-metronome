#!/usr/bin/env python3
"""Deterministically draw 1 blind Yosys mutation seed and 3 sealed protocols from a public block hash."""
import argparse
import hashlib
import json
import random
import re
import sys
from pathlib import Path

PROTOCOL_POOL = [
    "LIN",
    "DMX512",
    "I2S",
    "SENT",
    "MDIO",
    "Modbus-RTU",
    "HDLC",
    "RC5",
    "DShot",
    "SMBus",
]


def derive(block_hash: str):
    h = block_hash.strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", h):
        sys.exit(f"Invalid 64-hex-char SHA-256 block hash: {block_hash!r}")

    mut_digest = hashlib.sha256(f"metronome-fi:mutation-seed:{h}".encode()).digest()
    mut_seed = int.from_bytes(mut_digest[:4], "big") & 0x7FFFFFFF
    if mut_seed == 0:
        mut_seed = 1

    proto_digest = hashlib.sha256(f"metronome-fi:sealed-protocols:{h}".encode()).digest()
    rng = random.Random(proto_digest)
    drawn = rng.sample(PROTOCOL_POOL, 3)
    return mut_seed, drawn


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("block_hash", help="64-hex-char Bitcoin mainnet block hash mined after tag sealed-freeze-v1")
    ap.add_argument("--height", type=int, default=None, help="Bitcoin block height")
    ap.add_argument("--block-time", type=str, default=None, help="Bitcoin block UTC timestamp")
    ap.add_argument("--json-out", type=str, default="", help="Optional path to save draw record JSON")
    args = ap.parse_args()

    mut_seed, drawn = derive(args.block_hash)
    record = {
        "freeze_tag": "sealed-freeze-v1",
        "random_source": "Bitcoin mainnet block hash",
        "block_height": args.height,
        "block_time_utc": args.block_time,
        "block_hash": args.block_hash.strip().lower(),
        "blind_mutation_seed": mut_seed,
        "protocol_pool": PROTOCOL_POOL,
        "drawn_protocols": drawn,
        "classification": "self-implemented, randomly drawn",
    }
    print(json.dumps(record, indent=2))
    if args.json_out:
        Path(args.json_out).write_text(json.dumps(record, indent=2) + "\n")


if __name__ == "__main__":
    main()
