## Fix recommendations

### Recommended fix — strict equality or automatic refund

**Option 1 (simplest, matches business description): require exact payment**

```solidity
require(msg.value == amount * PRICE, "Wrong ether amount");
```

*Pros:* one-line change, unambiguous pricing, no owner-trust added.
*Cons:* breaks callers that habitually over-attach (they now revert instead of losing funds — still an improvement, and failures are visible).

**Option 2 (user-friendly): refund the surplus at the end of the mint**

```solidity
function mintNFTs(uint amount) public payable nonReentrant {
    address sender = msg.sender;
    uint cost = amount * PRICE;

    require(saleIsActive, "Sale is closed");
    require(amount != 0, "Amount should not be a zero");
    require(amount <= (MAX_PER_ACCOUNT - _alreadyMinted[sender]), "You have exceeded max NFT count for your account");
    require(amount <= (MAX_SUPPLY - _currentId), "Not enough NFT left to mint");
    require(msg.value >= cost, "Not enough ether to purchase NFT");

    _internalMint(sender, amount);

    uint refund = msg.value - cost;
    if (refund > 0) {
        (bool success, ) = sender.call{value: refund}("");
        require(success, "Refund failed");
    }
}
```

*Reentrancy note:* the refund external call is safe here — it is the **last** operation, `nonReentrant` blocks re-entry into `mintNFTs`, and `_internalMint` state is already finalized. Plain `call` (not `transfer`) also keeps compatibility with smart-contract wallets that would otherwise fail on the 2300-gas stipend.

**Option 3 (pull-payment, most robust): credit a per-user balance and add a claim function**

```solidity
mapping(address => uint) private _ethCredit;

// in mintNFTs, after _internalMint:
_ethCredit[sender] += msg.value - cost;

function claimRefund() external nonReentrant {
    uint owed = _ethCredit[msg.sender];
    require(owed > 0, "Nothing to claim");
    _ethCredit[msg.sender] = 0;
    (bool success, ) = msg.sender.call{value: owed}("");
    require(success, "Transfer failed");
}
```

*Pros:* no push-payment failure modes during mint; works for any receiver.
*Cons:* extra gas, users must claim.

### Hardening recommendations (secondary)

1. **Emit an event on any retained/residual value** so overpayments are at least observable:
   `event OverpaymentRefunded(address indexed to, uint amount);` / `event OverpaymentKept(address indexed from, uint amount);`
2. **Scope `withdraw()` to revenue accounting** — if Option 2/3 is adopted, `withdraw()` naturally only holds exact-price revenue; consider also sending to `owner()` rather than `msg.sender` for clarity.
3. **Document the payment semantics** in the NatSpec of `mintNFTs` (`@notice Excess ETH is NOT refunded` if Option 1 is not taken) so the behavior matches the business description or the description is corrected.

---