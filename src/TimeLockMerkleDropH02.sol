// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @title Secret Santa Hour 02 — Shepard Ascending: Twelve Semitones Without a Ceiling
/// @notice Records one claim per index during the fixed claim window.
/// @dev The brief gives the root but not the rule that produced its leaves, so the fixed owner
///      writes that rule once after launch (setLeafEncoding) and claims wait until it is written.
///      With a bound encoding claim() requires leaf == leafFor(encoding, index, msg.sender), so a
///      copied (leaf, proof), a sibling taken from someone's path and an internal node all revert.
///      The setter only accepts an encoding that reproduces a real entry under MERKLE_ROOT.
///      acceptOpaqueLeaves() is the owner's explicit alternative for a tree whose leaves commit to
///      no account: there a leaf is a bearer ticket and its first submitter is recorded.
contract TimeLockMerkleDropH02 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    uint8 public constant DROP_HOUR = 2;
    uint64 public constant UNLOCK_AT = 1798657200;
    uint64 public constant EXPIRES_AT = 1798743600;
    bytes32 public constant MERKLE_ROOT = 0x2789c1024f4c00c579c435adf278769e2c8b386d15c0f19fdaf6175cc9311923;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    /// @notice How the organizer's tree derives a leaf. H is keccak256, `index` a uint256 word.
    enum LeafEncoding {
        Unset, // claims wait
        Opaque, // leaf is not bound to index or caller (owner's explicit acceptance)
        StandardIndexAccount, // H(H(abi.encode(index, account))), OpenZeppelin StandardMerkleTree
        StandardAccountIndex, // H(H(abi.encode(account, index)))
        StandardAccount, // H(H(abi.encode(account))), index chosen by the claimant
        PackedIndexAccount, // H(abi.encodePacked(index, account))
        PackedAccountIndex, // H(abi.encodePacked(account, index))
        PackedAccount, // H(abi.encodePacked(account)), index chosen by the claimant
        PlainIndexAccount, // H(abi.encode(index, account))
        PlainAccountIndex, // H(abi.encode(account, index))
        PlainAccount // H(abi.encode(account)), index chosen by the claimant
    }

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    BitMaps.BitMap private _claimed;
    mapping(uint256 index => ClaimRecord) private _records;
    mapping(bytes32 leaf => bool) private _leafUsed;

    /// @notice The leaf rule in force. Written once by the owner, never changed afterwards.
    LeafEncoding public leafEncoding;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error DropNotExpired();
    error InvalidRecipient();
    error SweepFailed();
    error LeafEncodingNotSet();
    error LeafEncodingAlreadySet();
    error UnsupportedLeafEncoding();
    error LeafNotBoundToCaller();

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);
    event LeafEncodingSet(LeafEncoding encoding);

    /// @dev Deployment is independent of the caller and block timestamp.
    constructor() {}

    /// @notice Optional ETH can only leave via the post-expiry sweep.
    receive() external payable {}

    function owner() external pure returns (address) {
        return OWNER;
    }

    function symbol() external pure returns (string memory) {
        return "TLMD02";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) external view returns (bool) {
        return _claimed.get(index);
    }

    /// @notice An unused index returns zero for each field.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @dev Standard sorted-pair verification. An empty proof succeeds for the root itself.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    function isLeafClaimed(bytes32 leaf) external view returns (bool) {
        return _leafUsed[leaf];
    }

    /// @notice The leaf that `encoding` assigns to (index, account). Reverts for Unset and Opaque.
    function leafFor(LeafEncoding encoding, uint256 index, address account) public pure returns (bytes32) {
        if (encoding == LeafEncoding.StandardIndexAccount) return _hashTwice(abi.encode(index, account));
        if (encoding == LeafEncoding.StandardAccountIndex) return _hashTwice(abi.encode(account, index));
        if (encoding == LeafEncoding.StandardAccount) return _hashTwice(abi.encode(account));
        if (encoding == LeafEncoding.PackedIndexAccount) {
            return keccak256(bytes.concat(bytes32(index), bytes20(account)));
        }
        if (encoding == LeafEncoding.PackedAccountIndex) {
            return keccak256(bytes.concat(bytes20(account), bytes32(index)));
        }
        if (encoding == LeafEncoding.PackedAccount) return keccak256(bytes.concat(bytes20(account)));
        if (encoding == LeafEncoding.PlainIndexAccount) return keccak256(abi.encode(index, account));
        if (encoding == LeafEncoding.PlainAccountIndex) return keccak256(abi.encode(account, index));
        if (encoding == LeafEncoding.PlainAccount) return keccak256(abi.encode(account));
        revert UnsupportedLeafEncoding();
    }

    /// @notice Owner writes the tree's leaf rule, once. `index`, `account` and `proof` are any one
    ///         real entry of the tree: the rule is refused unless it reproduces that entry under
    ///         MERKLE_ROOT, so a rule that would make every genuine claim revert cannot be written.
    function setLeafEncoding(LeafEncoding encoding, uint256 index, address account, bytes32[] calldata proof) external {
        _checkOwnerAndUnset();
        if (!verifyLeaf(leafFor(encoding, index, account), proof)) revert InvalidProof();
        leafEncoding = encoding;
        emit LeafEncodingSet(encoding);
    }

    /// @notice Owner declares, once, that leaves commit to no account or index. A leaf is then a
    ///         bearer ticket: its first submitter is recorded, at any free index, and nobody else
    ///         can use that leaf again.
    function acceptOpaqueLeaves() external {
        _checkOwnerAndUnset();
        leafEncoding = LeafEncoding.Opaque;
        emit LeafEncodingSet(LeafEncoding.Opaque);
    }

    /// @notice Records msg.sender without transferring any assets. Consumes the index and the leaf.
    /// @dev With a bound encoding the leaf must be the caller's own for this index. With opaque
    ///      leaves an empty proof is refused: it would accept MERKLE_ROOT, a public value, as a leaf.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        LeafEncoding encoding = leafEncoding;
        if (encoding == LeafEncoding.Unset) revert LeafEncodingNotSet();
        if (_claimed.get(index) || _leafUsed[leaf]) revert AlreadyClaimed();
        if (encoding == LeafEncoding.Opaque) {
            if (proof.length == 0) revert InvalidProof();
        } else if (leaf != leafFor(encoding, index, msg.sender)) {
            revert LeafNotBoundToCaller();
        }
        if (!verifyLeaf(leaf, proof)) revert InvalidProof();

        // The expiry check bounds the timestamp to a uint64.
        uint64 claimedAt = uint64(block.timestamp);
        _claimed.set(index);
        _leafUsed[leaf] = true;
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});
        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice The fixed owner may recover the entire native balance starting at EXPIRES_AT.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert DropNotExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) return;
        emit Swept(to, amount);
        (bool sent,) = to.call{value: amount}("");
        if (!sent) revert SweepFailed();
    }

    function _checkOwnerAndUnset() private view {
        if (msg.sender != OWNER) revert NotOwner();
        if (leafEncoding != LeafEncoding.Unset) revert LeafEncodingAlreadySet();
    }

    function _hashTwice(bytes memory data) private pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(data)));
    }
}
