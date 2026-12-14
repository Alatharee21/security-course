#!/bin/bash
RPC=https://ethereum-rpc.publicnode.com
TO=0xb95712ac7fbf54ab3fd10c86fd1e9463c8461bf5
call() {
  curl -s -X POST "$RPC" -H 'Content-Type: application/json' \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_call\",\"params\":[{\"to\":\"$TO\",\"data\":\"$1\"},\"latest\"]}"
  echo
}
echo "saleIsActive:"; call 0x4f64b2be
echo "totalSupply:"; call 0x18160ddd
echo "owner:"; call 0x8da5cb5b
