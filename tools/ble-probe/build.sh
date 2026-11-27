#!/bin/sh
set -e
cd "$(dirname "$0")"
swiftc -O main.swift -o ble-probe \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
echo "built $(pwd)/ble-probe"
