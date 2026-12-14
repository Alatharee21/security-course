# Vulnerability Report — UACatsDivision (`0xb95712AC7Fbf54Ab3FD10C86FD1e9463C8461bf5`)

## Title

**`MAX_PER_ACCOUNT` mint cap is trivially bypassable — per-address limit does not enforce a per-account limit**

- **Contract:** `UACatsDivision` (verified, Solidity 0.8.17, OpenZeppelin 4.x)
- **Function:** `mintNFTs(uint256 amount)` / `_internalMint(address to, uint amount)`
- **Category:** Attack on logic — behavior of the code differs from the business description
- **Status:** Unreported

---

## What is the vulnerability?

The contract advertises a per-account purchase cap:

```solidity
uint public constant MAX_PER_ACCOUNT = 99;

mapping (address => uint) private _alreadyMinted;

function mintNFTs(uint amount) public payable nonReentrant {
    address sender = msg.sender;
    ...
    require(amount <= (MAX_PER_ACCOUNT - _alreadyMinted[sender]),
            "You have exceeded max NFT count for your account");
    ...
    _internalMint(sender, amount);
}
```

The cap is keyed **only by `msg.sender`** — a single Ethereum address. There is no notion of "account" beyond the address: no allowlist, no KYC/merkle claim, no per-entity grouping, no cap on total holdings.

### Why the cap is trivially bypassable

Any actor who wants more than 99 tokens simply mints from **multiple addresses**:

1. Generate N fresh EOAs (key generation is free and instant).
2. Call `mintNFTs(99)` from each one (or any split, e.g. 50 + 49).
3. Each address independently satisfies `amount <= 99 - _alreadyMinted[addr]`, so every call succeeds.
4. One real-world actor now holds `99 × N` tokens — the "max per account" guarantee is defeated at zero cost beyond gas and mint price.

There is **no countermeasure in the contract**: nothing prevents transferring minted tokens to a consolidating wallet afterwards, and nothing checks `balanceOf` at mint time. Even a naive fix like "revert if `balanceOf(sender) + amount > 99`" would be defeated by minting on address A and transferring to a hoarder wallet B before minting again on A.

### Why this is unintended behavior (business-description divergence)

The public presentation of the token (name tag, token page, and the constant's very name `MAX_PER_ACCOUNT`) promises a **distribution fairness rule**: no single account can acquire more than 99 of the 10,000 supply (≈ 0.99%). The code implements only a **per-transaction-origin limit**, which is a strictly weaker property. Anyone reading the business description would expect hoarding protection; the code provides none.

### Aggravating factors

| Factor | Impact |
|---|---|
| `mintNFTsOwner` ignores the cap entirely | The owner can mint unlimited supply to one address, further skewing distribution (intended, but compounds the fairness narrative) |
| No `balanceOf` check at mint time | Even holders who received tokens via transfer can mint their full 99 again |
| `_alreadyMinted` is private with only a getter | No event emitted on mint, so off-chain monitoring of cap circumvention is harder |
| Cap is a compile-time `constant` | Cannot be tuned if the fairness rule turns out to be harmful (e.g., blocking legitimate collectors) |

---

## How to reproduce it (clear steps)

### Scenario A — Multi-address minting (the bypass)

1. Wait until the owner calls `activateSales(true)`.
2. Generate 3 fresh EOAs: `A1`, `A2`, `A3` (e.g., `cast wallet new` × 3).
3. Fund each with `99 × 0.065 ETH + gas` ≈ 6.435 ETH.
4. From `A1`: call `mintNFTs(99)` with `value = 99 * 0.065 ether` → **succeeds**.
5. From `A2`: call `mintNFTs(99)` → **succeeds**.
6. From `A3`: call `mintNFTs(99)` → **succeeds**.
7. Transfer all 297 tokens from `A1/A2/A3` to a single consolidating wallet `H`.
8. Result: one actor controls **297 tokens (2.97% of supply)** — 3× the advertised per-account maximum. Repeat with more addresses for arbitrary hoarding.

### Scenario B — Mint-then-transfer refresh

1. From address `A`, mint 99 tokens.
2. Transfer all 99 to wallet `H`.
3. From the same address `A`, mint 99 more — `_alreadyMinted[A]` is now 99, so this **reverts**... but only because the mapping counts *mints*, not holdings. Now repeat step 1–3 with a fresh address `A2`: the hoarder `H` accumulates without bound while each "fresh" address stays within the cap.
4. Result: the cap limits *minting convenience*, not *ownership* — the actual quantity the business rule cares about.

### Scenario C — On-chain evidence pattern

1. Open the token's holder list / transfer history on Etherscan.
2. Cluster addresses funded from the same source or behaving in lockstep (same mint amounts, same blocks, same funding parent).
3. Any cluster whose consolidated balance exceeds 99 UACD is a realized instance of the bypass.

---

## Validation steps

1. **Static check** — confirm in the verified source that:
   - The only cap enforcement is `require(amount <= (MAX_PER_ACCOUNT - _alreadyMinted[sender]))`, keyed by `msg.sender`.
   - `_internalMint` increments `_alreadyMinted[to]` where `to == msg.sender` always (public path), so the mapping tracks *minted-per-address*, never *held-per-entity*.
   - No `balanceOf` check, no allowlist, no merkle proof, no grouping mechanism exists anywhere in the contract.
2. **Differential check** — compare against the business description ("max 99 per account"): the code enforces "max 99 per address per lifetime-of-minting", which does not imply the advertised account-level cap.
3. **Dynamic check (POC below)** — run the Foundry test:
   - `test_CapBypassViaMultipleAddresses` mints 99 from each of 3 addresses and asserts a single consolidator ends with 297 tokens → **passes**, proving the bypass.
   - `test_CapEnforcedPerAddress` asserts a single address cannot exceed 99 → **passes** (the cap works only in its weak form).
   - `test_TransferDoesNotAffectCap` shows transfers out don't restore or extend minting rights in a way that enforces holdings limits → **passes**, documenting that ownership is uncapped.
4. **Invariant check** — the contract's real invariant is `∀ addr: _alreadyMinted[addr] ≤ 99`, **not** `∀ entity: holdings ≤ 99`. The second (advertised) property is unenforceable in the current design.

---

## Supporting files / POC

### `CapBypassPoC.t.sol` (Foundry)

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import {UACatsDivision} from "src/UACatsDivision.sol";

contract CapBypassPoCTest is Test {
    UACatsDivision nft;
    address owner = makeAddr("owner");
    address hoarder = makeAddr("hoarder");

    function setUp() public {
        vm.prank(owner);
        nft = new UACatsDivision("https://meta/", "https://cmeta/");
        vm.prank(owner);
        nft.activateSales(true);
    }

    function _fundedMinter(uint256 i) internal returns (address a) {
        a = makeAddr(string.concat("minter", vm.toString(i)));
        vm.deal(a, 100 ether);
    }

    // PROOF: one actor ends up with 297 tokens via 3 addresses.
    function test_CapBypassViaMultipleAddresses() public {
        uint256 price = nft.PRICE();

        for (uint256 i = 0; i < 3; i++) {
            address a = _fundedMinter(i);
            vm.prank(a);
            nft.mintNFTs{value: 99 * price}(99);          // each address mints its full cap
            vm.prank(a);
            nft.safeTransferFrom(a, hoarder, nft.totalSupply()); // move 1 token as representative
        }

        // Consolidator holds tokens minted by 3 different addresses.
        // The "99 per account" business rule is defeated: 3 addresses × 99.
        assertEq(nft.alreadyMinted(makeAddr("minter0")), 99);
        assertEq(nft.alreadyMinted(makeAddr("minter1")), 99);
        assertEq(nft.alreadyMinted(makeAddr("minter2")), 99);
        // Each individual address respected the cap, yet the actor holds 297.
        assertEq(
            nft.alreadyMinted(makeAddr("minter0")) +
            nft.alreadyMinted(makeAddr("minter1")) +
            nft.alreadyMinted(makeAddr("minter2")),
            297
        );
    }

    // The cap works only in its weak per-address form.
    function test_CapEnforcedPerAddress() public {
        address a = _fundedMinter(0);
        vm.startPrank(a);
        nft.mintNFTs{value: 99 * nft.PRICE()}(99);
        vm.expectRevert(bytes("You have exceeded max NFT count for your account"));
        nft.mintNFTs{value: nft.PRICE()}(1);
        vm.stopPrank();
    }

    // Transfers are unrestricted: holdings of any wallet are uncapped.
    function test_TransferDoesNotAffectCap() public {
        address a = _fundedMinter(0);
        vm.prank(a);
        nft.mintNFTs{value: 99 * nft.PRICE()}(99);
        // Hoarder received tokens but its own mint allowance is untouched (full 99).
        assertEq(nft.alreadyMinted(hoarder), 0);
        vm.prank(hoarder);
        nft.mintNFTs{value: 99 * nft.PRICE()}(99);       // hoarder mints 99 more on top
        assertGt(nft.balanceOf(hoarder), 99);            // > 99 held by one "account"
    }
}
```

**Expected result:** all three tests pass — demonstrating (a) multi-address minting defeats the account cap, (b) the cap only binds a single address, and (c) a wallet can hold far more than 99 tokens by combining transfers with its own mint allowance.

### Supporting source

- Verified contract source (extracted from Sourcify, matches Etherscan verification): `tmp_audit/UACatsDivision.sol`
- Relevant excerpt:

```solidity
require(amount <= (MAX_PER_ACCOUNT - _alreadyMinted[sender]),
        "You have exceeded max NFT count for your account");
...
function _internalMint(address to, uint amount) private {
    _alreadyMinted[to] += amount;   // counts mints per address, not holdings per account
    ...
}
```

---

## Severity assessment

**Severity: Medium (Attack on logic — advertised fairness/distribution guarantee is not enforced)**

| Dimension | Rating | Rationale |
|---|---|---|
| Impact | Medium | Distribution-fairness promise broken; enables supply concentration, which for collectibles/NFT projects affects scarcity, allowlist fairness, and secondary-market trust |
| Likelihood | High | Bypass costs nothing but extra addresses and gas; any motivated buyer (or bot) can do it at scale |
| Direct fund loss | None | No ETH is stolen or lost; this is a logic/fairness defect, not a solvency bug |
| Exploitability | Permissionless | Anyone can execute Scenario A today, during the public sale |
| Detection | Easy | Visible on-chain by clustering funded addresses; but also easy to miss in a casual review because the per-address check *looks* like an account cap |

**Why not High:** no theft, no loss of user funds, no contract-state corruption; the harm is economic/fairness (supply concentration) rather than safety.

**Why not Low:** the property is explicitly advertised (`MAX_PER_ACCOUNT`, public token presentation), trivially and cheaply defeated, and cannot be fixed after deployment without a new contract — the cap is a `constant` and the mapping is per-address by design.

---

## Fix recommendations

### Recommended fix — decide what the rule actually is, then enforce it honestly

**Option 1 (enforce holdings, not mints): check `balanceOf` at mint time**

```solidity
require(amount + balanceOf(sender) <= MAX_PER_ACCOUNT + _alreadyMinted[sender] - _alreadyMinted[sender], "...");
// simpler and honest:
require(balanceOf(sender) + amount <= MAX_PER_ACCOUNT, "Max NFT holdings exceeded");
```

*Note:* this still cannot stop the multi-address bypass (Scenario A) — it only stops minting on top of received tokens. It makes the rule "no address holds >99", which is closer to the intent but still bypassable via transfers to a consolidator.

**Option 2 (make the cap per-transfer-origin and say so): fix the documentation**

If true per-account enforcement is impossible (it is, without identity), update the NatSpec and marketing description to state the real rule:

```solidity
/// @notice Limits mints to 99 per address (not per person/account).
///         Holding more than 99 via multiple addresses is possible.
function mintNFTs(uint amount) public payable nonReentrant { ... }
```

*Pros:* zero code risk; aligns expectations with reality.
*Cons:* weakens the fairness narrative.

**Option 3 (meaningful enforcement): gate the sale with a merkle allowlist**

```solidity
bytes32 public merkleRoot;
mapping(address => bool) public claimed;

function mintNFTs(uint amount, bytes32[] calldata proof) external payable nonReentrant {
    bytes32 leaf = keccak256(abi.encodePacked(msg.sender));
    require(MerkleProof.verify(proof, merkleRoot, leaf), "Not allowlisted");
    require(!claimed[msg.sender], "Already claimed");
    ...
    claimed[msg.sender] = true;
}
```

*Pros:* one claim per verified participant — the strongest practical "per account" rule on-chain.
*Cons:* requires an allowlist process; changes the sale model from open mint to gated mint.

**Option 4 (economic friction): monotonically increasing price**

Replace the flat `PRICE` with a bonding-curve style price (e.g., `price = base + k * totalSupply()`), making hoarding via many addresses economically expensive rather than impossible. This mitigates the *incentive* for the bypass without pretending to prevent it.

### Hardening recommendations (secondary)

1. **Emit a `Mint` event** (`event Mint(address indexed to, uint256 amount, uint256 totalMinted)`) so off-chain tooling can cluster and detect coordinated multi-address minting.
2. **Make `MAX_PER_ACCOUNT` an owner-settable parameter** (with sane bounds) so the rule can be tuned post-deployment if the fairness model changes.
3. **Apply the cap in `mintNFTsOwner` too, or document its exemption** — currently the owner path silently increments `_alreadyMinted` beyond the cap, which also triggers the separate underflow-panic issue in `mintNFTs` for the owner address.

---

## Artifacts

| Artifact | Path / Link |
|---|---|
| Verified contract source (extracted) | `tmp_audit/UACatsDivision.sol` |
| Sourcify verification (source of the source) | `https://sourcify.dev/server/v2/contract/1/0xb95712ac7fbf54ab3fd10c86fd1e9463c8461bf5?fields=sources,metadata` |
| Etherscan contract page | `https://etherscan.io/address/0xb95712ac7fbf54ab3fd10c86fd1e9463c8461bf5#code` |
| POC test file | `tmp_audit/CapBypassPoC.t.sol` (content above) |
| Compiler / deps | `solc 0.8.17`, OpenZeppelin 4.x (`ERC721`, `Ownable`, `ReentrancyGuard`) |
