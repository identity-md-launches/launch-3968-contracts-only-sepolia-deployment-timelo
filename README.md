# TimeLockMerkleDropH02

*Hour 02 — Shepard Ascending: Twelve Semitones Without a Ceiling*

The second of 24 hourly drops in the cee.wtf Secret Santa (#simsanta) series.

This Sepolia vault records the first successful submission for each index. It
charges no fee, issues no tokens and pays nothing to claimants. Callers pay
network gas. No funding is required.

**What a claim proves, and what it does not.** `claim()` accepts a
caller-supplied `bytes32` leaf only with a **nonempty** sibling path that
[`MerkleProof.verify`](https://github.com/OpenZeppelin/openzeppelin-contracts/blob/v5.1.0/contracts/utils/cryptography/MerkleProof.sol)
accepts against the root. With an empty path the root would verify as its own
leaf, and the root is public, so `claim()` rejects an empty proof with
`InvalidProof`. `verifyLeaf` remains exactly `MerkleProof.verify(proof,
MERKLE_ROOT, leaf)` as specified. As a result the root cannot be used as a leaf.
If the organizer's tree has exactly one leaf, nobody can claim, so the tree
must have at least two leaves. Each leaf can be recorded only once:
`isLeafClaimed(leaf)` reports this, and a reused leaf reverts with
`AlreadyClaimed` at any index.

Some limits remain, because the brief fixes an opaque leaf and an index that
is not part of the verified data:

- The contract does not hash the leaf, so it cannot bind the leaf to an
  index or to the sender. Anyone who has seen a valid `(leaf, proof)`, for
  example in the mempool, can submit it first and be recorded as claimant.
  Anyone who learns a leaf's path also learns its sibling leaf and that
  sibling's path.
- An internal node of the tree, given with its shorter nonempty path, also
  verifies.
- A claim can use any unused index.

A record therefore shows who submitted a given tree entry first. It does not
show eligibility. If the organizer's leaves encode `(index, account)`, the
requester has to confirm that encoding before claims can be bound to it. The
author has not guessed an encoding.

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

The owner is the launch owner this job was given (`$owner` for this Sepolia
launch, `0x293a…cef3`). It is fixed in code because the brief requires zero
constructor arguments, so a factory deployment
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
   `AlreadyClaimed` (used index or used leaf) and `InvalidProof` (empty or
   failing path) in that order. On success it sets one
   bit in a 256-index word, marks the leaf used, stores the sender, leaf and timestamp, and emits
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
tree data. Success cases therefore take the deployed runtime, put the root
of a four-leaf test tree (double-hashed `(index, account)` leaves) in place of
the 32-byte root, and claim along real two-sibling paths. Tests check that the
real root with an empty proof is rejected. They also cover leaf replay at
another index, invalid leaves and siblings, bitmap boundaries, event contents,
error precedence, ETH accounting, failed transfers and owner reentrancy. No
proof from the organizer's own tree was available for validation.

The required sources and licenses are vendored under `lib/` from
[OpenZeppelin Contracts v5.1.0](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.1.0)
and [forge-std v1.12.0](https://github.com/foundry-rs/forge-std/tree/v1.12.0)
(tests only). No dependency download or separate library deployment is needed.
