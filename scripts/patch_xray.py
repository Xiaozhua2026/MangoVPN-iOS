#!/usr/bin/env python3
"""Patch xray-core's websocket dialer so it attaches X-Mango-Proof.

Usage: python3 patch_xray.py <path-to-Xray-core>
"""
import pathlib
import sys

ANCHOR = '''\tif header.Get("Host") == "" {
\t\theader.Set("Host", dest.Address.String())
\t}
\tif ed != nil {
'''

INJECT = '''\tif header.Get("Host") == "" {
\t\theader.Set("Host", dest.Address.String())
\t}
\tif proof := MangoProof(header.Get("X-Mango-Lease"), header.Get("Host")); proof != "" {
\t\theader.Set("X-Mango-Proof", proof)
\t}
\tif ed != nil {
'''


def main() -> int:
    root = pathlib.Path(sys.argv[1])
    p = root / "transport/internet/websocket/dialer.go"
    s = p.read_text()
    if "X-Mango-Proof" in s:
        print("dialer.go already patched")
        return 0
    if ANCHOR not in s:
        print("anchor not found in", p)
        return 1
    p.write_text(s.replace(ANCHOR, INJECT, 1))
    print("patched", p)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
