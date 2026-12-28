# TimeLockMerkleDropH02

*Hour 02 — Shepard Ascending: Twelve Semitones Without a Ceiling*

The second of 24 hourly drops in the cee.wtf Secret Santa (#simsanta) series.

This Sepolia vault records the first successful submission for each index. It
charges no fee, issues no tokens and pays nothing to claimants. Callers pay
network gas. No funding is required.

**The owner has one thing to do after launch, and claims wait for it.** The
brief gives the Merkle root but not the rule that turned each recipient into
a leaf, and that rule cannot be derived from a root. See
[After launch](#after-launch): until the owner writes the rule, `claim()`
reverts with `LeafEncodingNotSet`.

**What a claim proves.** Once a bound leaf rule is written, `claim(index,
leaf, proof)` requires `leaf == leafFor(leafEncoding, index, msg.sender)`
and then `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`
([OpenZeppelin v5.1.0](https://github.com/OpenZeppelin/openzeppelin-contracts/blob/v5.1.0/contracts/utils/cryptography/MerkleProof.sol)).
A record therefore names the account the organizer's tree names:

- A `(leaf, proof)` copied from the mempool reverts with
  `LeafNotBoundToCaller` for anyone but its holder, at every index.
- The sibling leaf that a path reveals belongs to its own account and
  reverts the same way for anyone else.
- An internal node of the tree is not `leafFor(...)` of any caller and
  reverts the same way.
- With an `…IndexAccount` or `…AccountIndex` rule the holder can only claim
  at the index the tree gives them. With an account-only rule the tree names
  no index, so the holder picks any free one, once.

`verifyLeaf` remains exactly `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` as
specified, and `isLeafClaimed(leaf)` reports whether a leaf has been recorded.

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
grants the factory no authority. The owner has two powers: writing the leaf
rule once ([After launch](#after-launch)) and the post-expiry sweep. There is
no transfer of ownership, pause, upgrade, root change or window extension, and
a written leaf rule can never be changed or cleared. Deployment succeeds at any timestamp.
Deploying late shortens the usable window, and deployment at or after expiry
leaves claims permanently closed.

## After launch

One setting, written once by the owner `0x293a…cef3`. Nothing else is
configurable.

| Setting | Setter | What to set it to | Where the owner gets it |
| --- | --- | --- | --- |
| `leafEncoding` | `setLeafEncoding(uint8 encoding, uint256 index, address account, bytes32[] proof)` | The rule the Hour 02 tree was built with (table below), plus any one real entry of the tree as a witness | The script or tool that produced `MERKLE_ROOT`, and its output for one recipient |
| `leafEncoding` (alternative) | `acceptOpaqueLeaves()` | Only if the leaves commit to no account | Same |

`H` is keccak256 and `index` is a 32-byte word. Pairs are sorted, as
`MerkleProof` expects.

| `encoding` | Name | Leaf |
| --- | --- | --- |
| 2 | `StandardIndexAccount` | `H(H(abi.encode(index, account)))`, OpenZeppelin `StandardMerkleTree` with `["uint256","address"]` |
| 3 | `StandardAccountIndex` | `H(H(abi.encode(account, index)))`, `StandardMerkleTree` with `["address","uint256"]` |
| 4 | `StandardAccount` | `H(H(abi.encode(account)))`, `StandardMerkleTree` with `["address"]` |
| 5 | `PackedIndexAccount` | `H(abi.encodePacked(index, account))` |
| 6 | `PackedAccountIndex` | `H(abi.encodePacked(account, index))` |
| 7 | `PackedAccount` | `H(abi.encodePacked(account))`, the usual merkletreejs allowlist |
| 8 | `PlainIndexAccount` | `H(abi.encode(index, account))` |
| 9 | `PlainAccountIndex` | `H(abi.encode(account, index))` |
| 10 | `PlainAccount` | `H(abi.encode(account))` |

How to do it:

1. Pick one recipient from the tree: their `index`, `account` and sibling
   path. Call the pure view `leafFor(encoding, index, account)` and compare
   it with that recipient's leaf in the tree output, or call
   `verifyLeaf(leafFor(...), proof)` and expect `true`.
2. Send `setLeafEncoding(encoding, index, account, proof)` from the owner
   wallet. The contract recomputes the witness leaf and verifies it under
   `MERKLE_ROOT`. A rule that does not reproduce a real entry reverts with
   `InvalidProof` and writes nothing, so a wrong rule cannot be locked in and
   the owner can try again. A single-entry tree uses an empty `proof`.
3. `leafEncoding()` then returns the number and `LeafEncodingSet` is emitted.
   Any later call to either setter reverts with `LeafEncodingAlreadySet`.

Do this before `UNLOCK_AT` (2026-12-30 19:00:00 UTC). It can still be done
during the window, and claims start from that block, but the window is not
extended. If it is never done, nobody can claim.

**If no rule in the table reproduces the tree** (for example the leaves also
hash an amount, a gift id or a secret), the leaves cannot be bound to a
caller by this contract. The owner then chooses between leaving the vault
closed and calling `acceptOpaqueLeaves()`. That call is the owner's explicit
acceptance of bearer semantics, and it is also final:

- Whoever first submits a leaf with a nonempty valid path is recorded as its
  claimant, at whichever free index they name. That includes someone who
  copied a pending claim from the mempool.
- A path reveals its sibling leaf and that sibling's path, so the sibling's
  entry can be taken the same way before its holder acts.
- An internal node of the tree with its shorter nonempty path is accepted as
  if it were a leaf.
- A leaf is consumed by its first use. The intended holder of a leaf that
  someone else submitted first gets `AlreadyClaimed` at every index and has
  no way to be recorded.
- An empty path is refused with `InvalidProof`, because the public root would
  otherwise pass as a leaf. A single-entry tree is therefore unclaimable in
  this mode.

Do not call `acceptOpaqueLeaves()` for a tree whose leaves do match a rule in
the table: it would discard the protection that rule gives.

## Operating the drop

1. **Before launch**, the organizer should confirm the root, the leaf rule,
   owner and dates. Arrange independent review before entrusting
   funds. The launch service handles the manifest, deployment and source
   verification for this single application.
2. **After launch**, confirm the chain, published address, runtime and getters
   against the approved build. Write the leaf rule as described in
   [After launch](#after-launch). Publish the address and each recipient's
   index, leaf and sibling path. Anyone can
   call `verifyLeaf(leaf, proof)` at any time. Supply siblings from leaf to root,
   with sorted pairs hashed using Keccak-256.
3. **During the 86,400-second window**, check `isWindowOpen()`,
   `leafEncoding()` and `isClaimed(index)`, then submit
   `claim(index, leaf, proof)` with zero ETH from the account the tree names.
   The inclusion block's timestamp controls acceptance. Allow time for
   inclusion. The contract checks, in this order, `NotYetUnlocked`,
   `DropExpired`, `LeafEncodingNotSet`, `AlreadyClaimed` (used index or used
   leaf), `LeafNotBoundToCaller` (bound rule: the leaf is not the caller's
   for this index) and `InvalidProof`. On success it sets one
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

## Decisions made without the requester

The question "how was each leaf under `MERKLE_ROOT` computed, and does it
commit to the claimant and index?" was put to the requester and not answered.

- **Open:** the leaf rule. **Chosen:** it is an owner-only setting, written
  once and checked against the tree when written, and claims wait until
  then. **Why:** a rule guessed in code and wrong would make every genuine
  claim revert for the whole window on a contract that cannot be changed,
  and leaving leaves unbound lets a copied claim displace its holder.
- **Open:** which rules to offer. **Chosen:** the nine in the table, covering
  `(index, account)`, `(account, index)` and `(account)` under the three
  common hashings, plus the explicit opaque acceptance. **Why:** these are
  the forms that OpenZeppelin's `StandardMerkleTree`, Uniswap-style
  distributors and merkletreejs allowlists produce for a drop with no amount.
- **Brief versus this setting:** the brief asks for no admin beyond the
  post-expiry sweep. The one-time leaf rule is a second owner power. It
  exists because the network's rule for a value nobody supplied is an
  owner setting written once, and that rule takes precedence. The power
  cannot pause, reopen, reroute or alter anything after it is used.
- **Empty proofs:** with a bound rule an empty proof is allowed, since the
  leaf is tied to the caller and a single-entry tree is then legitimate. With
  opaque leaves it stays refused.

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
of a test tree in place of the 32-byte root, write the leaf rule as the owner
and claim along real sibling paths. They cover:

- the window: revert at `UNLOCK_AT - 1`, claims at `UNLOCK_AT` and
  `EXPIRES_AT - 1`, revert at `EXPIRES_AT`, duplicates, error precedence,
  bitmap boundaries and event contents;
- the leaf rule: claims wait while it is unset, only the owner writes it,
  only once, a rule or witness that does not reproduce the tree is refused
  (including on the launch root), and each of the nine rules is exercised on
  its own tree at both window edges;
- binding: a copied `(leaf, proof)`, a sibling taken from a path and an
  internal node all revert for a stranger, after which both holders are
  recorded at their own index; a fuzz test repeats this over random indices,
  accounts, times and rules;
- opaque mode: the bearer semantics listed above, including the holder's
  lockout, the refused empty proof and leaf replay;
- the sweep: owner and expiry gating, ETH accounting, failed transfers and
  owner reentrancy.

No proof from the organizer's own tree was available, so no test claims
against the launch root. This suite is not a security audit.

The required sources and licenses are vendored under `lib/` from
[OpenZeppelin Contracts v5.1.0](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.1.0)
and [forge-std v1.12.0](https://github.com/foundry-rs/forge-std/tree/v1.12.0)
(tests only). No dependency download or separate library deployment is needed.
