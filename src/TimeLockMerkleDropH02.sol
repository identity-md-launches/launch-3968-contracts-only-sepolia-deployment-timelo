// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @title Secret Santa Hour 02 — Shepard Ascending: Twelve Semitones Without a Ceiling
/// @notice Records the first successful caller per index during the fixed claim window.
/// @dev The supplied leaf is opaque. A proof authenticates neither the caller nor the index.
///      claim() requires a nonempty path, so the public root itself never passes as a leaf,
///      and each leaf can be recorded at most once, so one tree entry yields one record.
contract TimeLockMerkleDropH02 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    uint8 public constant DROP_HOUR = 2;
    uint64 public constant UNLOCK_AT = 1798657200;
    uint64 public constant EXPIRES_AT = 1798743600;
    bytes32 public constant MERKLE_ROOT = 0x2789c1024f4c00c579c435adf278769e2c8b386d15c0f19fdaf6175cc9311923;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    BitMaps.BitMap private _claimed;
    mapping(uint256 index => ClaimRecord) private _records;
    mapping(bytes32 leaf => bool) private _leafUsed;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error DropNotExpired();
    error InvalidRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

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

    /// @notice Records msg.sender without transferring any assets. Consumes the index and the leaf.
    /// @dev An empty proof is refused: it would accept MERKLE_ROOT, a public value, as a leaf.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (_claimed.get(index) || _leafUsed[leaf]) revert AlreadyClaimed();
        if (proof.length == 0 || !verifyLeaf(leaf, proof)) revert InvalidProof();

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
}
