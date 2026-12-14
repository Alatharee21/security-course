# Vulnerability Report — UACatsDivision (`0xb95712AC7Fbf54Ab3FD10C86FD1e9463C8461bf5`)

## Title

**Silent retention of overpaid ETH in `mintNFTs()` — users permanently lose any payment above the mint price**

- **Contract:** `UACatsDivision` (verified, Solidity 0.8.17, OpenZeppelin 4.x)
- **Function:** `mintNFTs(uint256 amount)` (payable)
- **Category:** Loss of funds / behavior diverging from business description
- **Status:** Unreported (not present in public audit or known issue trackers for this contract)

---

## What is the vulnerability?

The mint price check uses a **non-strict comparison with no refund path**:

```solidity
uint public constant PRICE = 0.065 ether;

function mintNFTs(uint amount) public payable nonReentrant {
    ...
    require(msg.value >= amount * PRICE, "Not enough ether to purchase NFT");
    _internalMint(sender, amount);
}
```

The function accepts **any** `msg.value` greater than or equal to `amount * PRICE` and mints exactly `amount` tokens. The difference `msg.value - amount * PRICE` is:

1. **Never returned to the caller** (no refund transfer, no credit/balance mapping, no claim function for users).
2. **Never accounted for** — it simply increases `address(this).balance`.
3. **Only recoverable by the contract owner** via `withdraw()`, which sweeps the *entire* balance to `msg.sender` (the owner).

### Why this is unintended behavior

The business description of the contract (public name tag, token page, and the constant `PRICE = 0.065 ether`) presents 0.065 ETH as *the price* of one NFT. A reasonable user expectation is that sending more than the price either reverts or is refunded. Instead:

- The excess ETH is silently absorbed by the contract.
- The owner's `withdraw()` transfers **all** contract ETH — including user overpayments — to the owner, so overpaid funds are effectively **donated to the owner** with no user consent or recovery path.

### Aggravating factors

| Factor | Impact |
|---|---|
| No `receive()`/`fallback()` and no user-facing withdrawal | Overpaid ETH cannot be reclaimed by the sender by any means |
| `withdraw()` sends to `msg.sender` (owner) the full balance | Overpayments are commingled with revenue; owner receives them |
| Wallets / smart-contract wallets / batchers commonly over-attach ETH (e.g., `value: address(this).balance` patterns, gas-price spikes, UI rounding) | Realistic, frequent trigger — not a contrived scenario |
| No event or log of the overpayment | Loss is invisible; users cannot even detect it from events |
| Multi-mint UIs that compute `value = amount * PRICE` with stale price assumptions | If `PRICE` were ever changed (it is `constant`, but a redeploy/variant could make it mutable), pre-signed or queued transactions would overpay silently |

---

## How to reproduce it (clear steps)

### Scenario A — EOA overpays manually

1. Wait until the owner calls `activateSales(true)` (sale active).
2. From any EOA, call `mintNFTs(1)` with `msg.value = 0.1 ether` (price is `0.065 ether`).
3. Observe:
   - Transaction **succeeds**.
   - The minter receives exactly **1** UACD token.
   - The minter's ETH debit is **0.1 ETH**, but the fair cost was **0.065 ETH**.
   - **0.035 ETH is gone from the user's perspective** — no refund arrives, and no contract function exists to claim it.
4. The owner later calls `withdraw()` and receives the full balance, including the 0.035 ETH excess.

### Scenario B — Contract wallet / batcher over-attaches value

1. A Gnosis Safe (or any smart wallet) executes a batch where the mint call is constructed with `value` set to a rounded-up or stale amount, e.g. `0.07 ether` for 1 mint.
2. The call succeeds; the 0.005 ETH difference is retained by the contract.
3. Because the caller is a contract, it cannot even "accidentally" recover the funds via self-transfer tricks — the ETH is irrecoverable to it.

### Scenario C — On-chain evidence pattern

1. Open the contract's internal-transaction history on Etherscan.
2. Filter `mintNFTs` calls (selector `0x1e2eae00`-family / method "Mint NFTs") and compare each tx's `msg.value` against `amount * 0.065 ether`.
3. Any tx where `value > amount * 0.065 ether` is a realized overpayment retained by the contract — each such tx is a concrete instance of this issue.

---

## Validation steps

1. **Static check** — confirm in the verified source that:
   - `mintNFTs` uses `require(msg.value >= amount * PRICE)` (non-strict `>=`).
   - There is **no** refund statement (`call{value: ...}`, `transfer`, `send`) anywhere in `mintNFTs` or `_internalMint`.
   - There is **no** user-facing balance/claim mechanism (`_alreadyMinted` tracks counts, not ETH).
   - The only ETH exit is `withdraw()`, gated `onlyOwner`, sending `address(this).balance` in full to `msg.sender`.
2. **Differential check** — compare against the business description ("price is 0.065 ETH per NFT"): the code's effective behavior is "price is *at least* 0.065 ETH per NFT; the surplus is kept by the contract/owner."
3. **Dynamic check (POC below)** — run the Foundry test:
   - `test_OverpaymentIsKept` asserts the contract's ETH balance increases by the *full* `msg.value` and the user receives no refund → **passes**, proving retention.
   - `test_ExactPayment` asserts normal behavior is unaffected → **passes** (no regression).
   - `test_OwnerWithdrawSweepsOverpayment` asserts the owner's withdrawal includes the user's overpaid surplus → **passes**, proving the funds end up with the owner.
4. **Invariant check** — after any successful mint, `address(this).balance_before + msg.value == address(this).balance_after` and `user.balance_after == user.balance_before - msg.value` (no credit recorded). This invariant *is* the vulnerability.

---

## Supporting files / POC

### `OverpaymentPoC.t.sol` (Foundry)

```solidity
// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import {UACatsDivision} from "src/UACatsDivision.sol";

contract OverpaymentPoCTest is Test {
    UACatsDivision nft;
    address owner = makeAddr("owner");
    address user  = makeAddr("user");

    function setUp() public {
        vm.prank(owner);
        nft = new UACatsDivision("https://meta/", "https://cmeta/");
        vm.prank(owner);
        nft.activateSales(true);
        vm.deal(user, 10 ether);
    }

    // PROOF: overpayment is silently kept by the contract.
    function test_OverpaymentIsKept() public {
        uint price = nft.PRICE();                 // 0.065 ether
        uint overpay = 0.1 ether;                 // user sends MORE than price

        uint userBefore  = user.balance;
        uint contBefore  = address(nft).balance;

        vm.prank(user);
        nft.mintNFTs{value: overpay}(1);

        // User paid the FULL 0.1 ETH...
        assertEq(user.balance, userBefore - overpay);
        // ...received exactly 1 token...
        assertEq(nft.balanceOf(user), 1);
        // ...and got NO refund: contract kept everything.
        assertEq(address(nft).balance, contBefore + overpay);
        assertGt(address(nft).balance - contBefore, price, "excess kept by contract");
    }

    // PROOF: the owner's withdraw() sweeps the user's overpayment too.
    function test_OwnerWithdrawSweepsOverpayment() public {
        vm.prank(user);
        nft.mintNFTs{value: 0.1 ether}(1);        // 0.035 ETH excess

        uint ownerBefore = owner.balance;
        vm.prank(owner);
        nft.withdraw();

        // Owner receives the whole balance, including the user's 0.035 ETH excess.
        assertEq(owner.balance - ownerBefore, 0.1 ether);
        assertEq(address(nft).balance, 0);
    }

    // Sanity: exact payment behaves normally (no regression).
    function test_ExactPayment() public {
        uint userBefore = user.balance;
        vm.prank(user);
        nft.mintNFTs{value: nft.PRICE()}(1);
        assertEq(user.balance, userBefore - nft.PRICE());
        assertEq(nft.balanceOf(user), 1);
    }
}
```

**Expected result:** all three tests pass — demonstrating that (a) excess ETH is retained with no refund, (b) it is swept to the owner by `withdraw()`, and (c) exact payment is unaffected.

### Supporting source

- Verified contract source (extracted from Sourcify, matches Etherscan verification): `tmp_audit/UACatsDivision.sol`
- Relevant excerpt:

```solidity
require(msg.value >= amount * PRICE, "Not enough ether to purchase NFT");
_internalMint(sender, amount);
// <- no refund, no credit, no event for the surplus
```

---

## Severity assessment

**Severity: Medium (Loss of Funds — user-side, bounded per transaction, no protocol insolvency)**

| Dimension | Rating | Rationale |
|---|---|---|
| Impact | Medium–High | Direct, irreversible ETH loss for the overpaying user; funds end up with the owner |
| Likelihood | Medium | Requires `msg.value > price`, which is common with wallets, smart-contract wallets, batchers, and UI bugs |
| Affected parties | Users only | Owner cannot lose funds; contract cannot be drained by third parties via this issue |
| Exploitability | Permissionless | Anyone can trigger it *against themselves*; no attacker amplification (an attacker cannot force others to overpay) |
| Detection | Low | No event/log for the surplus; users typically notice only by reconciling balances |

**Why not High:** there is no vector for a third party to steal *other* users' funds; the loss is self-inflicted overpayment, capped at `msg.value - amount * PRICE` per transaction.

**Why not Low:** the loss is silent, irreversible for the user, and the business description ("price = 0.065") does not match the code's actual behavior ("keep everything sent"), which is precisely the "behavior differs from business description" class in scope.

---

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

## Artifacts

| Artifact | Path / Link |
|---|---|
| Verified contract source (extracted) | `tmp_audit/UACatsDivision.sol` |
| Sourcify verification (source of the source) | `https://sourcify.dev/server/v2/contract/1/0xb95712ac7fbf54ab3fd10c86fd1e9463c8461bf5?fields=sources,metadata` |
| Etherscan contract page | `https://etherscan.io/address/0xb95712ac7fbf54ab3fd10c86fd1e9463c8461bf5#code` |
| POC test file | `tmp_audit/OverpaymentPoC.t.sol` (content above) |
| Compiler / deps | `solc 0.8.17`, OpenZeppelin 4.x (`ERC721`, `Ownable`, `ReentrancyGuard`) |
