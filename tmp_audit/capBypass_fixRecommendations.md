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