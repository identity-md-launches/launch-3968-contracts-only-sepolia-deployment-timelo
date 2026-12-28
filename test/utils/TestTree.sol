// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH02} from "../../src/TimeLockMerkleDropH02.sol";

/// @notice Lets a claim succeed the way a participant's does: with a leaf and its sibling path.
/// @dev The organizer's leaves are not public, so the drop under test is the deployed runtime with
///      only the 32-byte root swapped for the root of an eight-leaf sorted-pair keccak256 tree.
///      These leaves name no account, so the owner's acceptOpaqueLeaves() goes with them.
abstract contract TestTree is Test {
    bytes32 internal constant ROOT = 0x2789c1024f4c00c579c435adf278769e2c8b386d15c0f19fdaf6175cc9311923;

    /// @dev Root of the leaves below, computed outside Solidity with `cast keccak`.
    bytes32 internal constant TREE_ROOT = 0x8e612b28dcb28b22120543ab6da08e0d31eec6eb2722d5d43a2afd6b0ebdba48;
    uint256 internal constant LEAVES = 8;
    address private constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    /// @dev The drop over TREE_ROOT, opened for its opaque leaves by the owner.
    function _deployWithTestTree() internal returns (TimeLockMerkleDropH02 drop) {
        drop = _deployWithRoot(TREE_ROOT);
        vm.prank(LAUNCH_OWNER);
        drop.acceptOpaqueLeaves();
    }

    /// @dev Deploys the drop and swaps its root for `newRoot`. No leaf rule is written.
    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH02 drop) {
        drop = new TimeLockMerkleDropH02();
        bytes memory code = address(drop).code;
        bytes32 oldRoot = ROOT;
        uint256 replaced;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word != oldRoot) continue;
            assembly ("memory-safe") {
                mstore(add(add(code, 32), i), newRoot)
            }
            ++replaced;
        }
        require(replaced > 0, "root not found in runtime");
        vm.etch(address(drop), code);
        require(drop.MERKLE_ROOT() == newRoot, "root not replaced");
    }

    function _leaf(uint256 i) internal pure returns (bytes32) {
        require(i < LEAVES, "no such leaf");
        return keccak256(abi.encode(i));
    }

    /// @dev The three siblings of leaf `i`, from leaf to root.
    function _proof(uint256 i) internal pure returns (bytes32[] memory proof) {
        proof = new bytes32[](3);
        proof[0] = _leaf(i ^ 1);
        proof[1] = _node(1, (i / 2) ^ 1);
        proof[2] = _node(2, (i / 4) ^ 1);
    }

    /// @dev Node `i` of a level; level 0 holds the leaves, level 3 the root.
    function _node(uint256 level, uint256 i) internal pure returns (bytes32) {
        if (level == 0) return _leaf(i);
        bytes32 a = _node(level - 1, 2 * i);
        bytes32 b = _node(level - 1, 2 * i + 1);
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }
}
