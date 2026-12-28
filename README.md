# TimeLockMerkleDropH02

*Hour 02 — Shepard Ascending: Twelve Semitones Without a Ceiling*

The second of 24 hourly drops in the cee.wtf Secret Santa (#simsanta) series.

This Sepolia vault records the first successful submission for each index. It
charges no fee, issues no tokens and pays nothing to claimants. Callers pay
network gas. No funding is required.

**Anyone can claim any unused index during the window.** The specified
[`MerkleProof.verify`](https://github.com/OpenZeppelin/openzeppelin-contracts/blob/v5.1.0/contracts/utils/cryptography/MerkleProof.sol)
checks a caller-supplied `bytes32` against the root. An empty path leaves the
input unchanged, so the public root itself passes with an empty proof. Neither
the index nor the sender enters the verification. A caller can reuse a proof
at other indices or submit first at someone else's index. A record establishes
who submitted first. Do not use it to authorize rewards or establish recipient
eligibility. If eligibility is required, resolve the leaf encoding and its
binding to index and claimant before launch.

## Launch parameters

| Parameter | Value |
| --- | --- |
| Chain | Sepolia (`11155111`) |
| Application | [`src/TimeLockMerkleDropH02.sol`](src/TimeLockMerkleDropH02.sol), contract `TimeLockMerkleDropH02` |
| Constructor | No arguments, zero ETH, no initializer or library addresses |
| `symbol()` / `totalSupply()` | `TLMD02` / `0` |
| `DROP_HOUR` | `2` |
| `UNLOCK_AT` (inclusive) | `1798657200` · 2026-12-30 19:00:00 UTC |
| `EXPIRES_AT` (exclusive for claims) | `1798743600` · 2026-12-31 19:00:00 UTC |
| `MERKLE_ROOT` | `0x2789c1024f4c00c579c435adf278769e2c8b386d15c0f19fdaf6175cc9311923` |
| Fixed `owner()` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |

The owner is the supplied launch address, fixed in code so a factory deployment
grants the factory no authority. There is no transfer of ownership, pause,
upgrade, root change or window extension. Deployment succeeds at any timestamp.
Deploying late shortens the usable window, and deployment at or after expiry
leaves claims permanently closed.

## Operating the drop

1. **Before launch**, the organizer should confirm the root, intended claim
   semantics, owner and dates. Arrange independent review before entrusting
   funds. The launch service handles the manifest, deployment and source
   verification for this single application.
2. **After launch**, confirm the chain, published address, runtime and getters
   against the approved build. No settings need to be written. Publish the
   address and any intended indices, raw leaves and sibling paths. Anyone can
   call `verifyLeaf(leaf, proof)` at any time. Supply siblings from leaf to root,
   with sorted pairs hashed using Keccak-256.
3. **During the 86,400-second window**, check `isWindowOpen()` and
   `isClaimed(index)`, then submit `claim(index, leaf, proof)` with zero ETH.
   The inclusion block's timestamp controls acceptance. Allow time for
   inclusion. The contract checks `NotYetUnlocked`, `DropExpired`,
   `AlreadyClaimed` and `InvalidProof` in that order. On success it sets one
   bit in a 256-index word, stores the sender, leaf and timestamp, and emits
   `DropClaimed` with indexed hour, index and claimant. Read
   `claimRecord(index)` for `(address claimant, bytes32 leaf, uint64 claimedAt)`.
   Unused indices return three zero values. Records persist after expiry.
4. **From expiry onward**, only the owner may call
   `sweepAfterExpiry(address payable to)`. Plain ETH transfers are accepted
   at any time and confer no rights. The owner must keep its wallet secure and
   verify the recipient. Zero and the vault itself are invalid
   destinations. A successful nonempty sweep sends the entire native balance
   and emits `Swept`. An empty balance is a no-op. ReentrancyGuard blocks
   nested sweeps. A failed payment reverts and the owner can retry. Later
   deposits can be swept again. There is no token recovery function.

## Build and test

The Solidity source targets `^0.8.24`. The default profile pins solc 0.8.26
to compile alongside the launch checks, which require exactly that version.
The `solc_0824` profile pins 0.8.24 for the requested compiler. Both use
Cancun, 200 optimizer runs and `bytecode_hash = "none"`. Use the same
profile for bytecode comparison and explorer verification as for deployment.

With Foundry and the corresponding compiler versions installed, run from the
repository root.

```sh
forge fmt --check
forge build --offline
forge test --offline --fuzz-seed 0x25c709e035ba7659b23a3bd8deb742ca1050435dc5ed47ac94b1f498c98c1a75
forge build --offline --profile solc_0824
forge test --offline --profile solc_0824 --fuzz-seed 0x25c709e035ba7659b23a3bd8deb742ca1050435dc5ed47ac94b1f498c98c1a75
```

The [tests](test/TimeLockMerkleDropH02.t.sol) use local time warps and
require no RPC, keys or external state. The brief supplied a root without
tree data. Success cases use the actual root and empty proof. Tests also
exercise invalid leaves and siblings, bitmap boundaries, event contents,
error precedence, ETH accounting, failed transfers and owner reentrancy.
No nonempty proof from the organizer's tree was available for validation.

The required sources and licenses are vendored under `lib/` from
[OpenZeppelin Contracts v5.1.0](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.1.0)
and [forge-std v1.12.0](https://github.com/foundry-rs/forge-std/tree/v1.12.0)
(tests only). No dependency download or separate library deployment is needed.
