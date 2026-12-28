// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH02} from "../src/TimeLockMerkleDropH02.sol";

abstract contract Hour02Test is Test {
    uint64 internal constant OPEN = 1798657200;
    uint64 internal constant END = 1798743600;
    bytes32 internal constant ROOT = 0x2789c1024f4c00c579c435adf278769e2c8b386d15c0f19fdaf6175cc9311923;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    address internal constant CAROL = address(0xCA201);
    address internal constant DAVE = address(0xDA7E);

    TimeLockMerkleDropH02 internal drop;

    // A four-leaf test tree (OpenZeppelin standard double-hashed leaves, sorted pairs).
    bytes32 internal l0;
    bytes32 internal l1;
    bytes32 internal l2;
    bytes32 internal l3;
    bytes32 internal h01;
    bytes32 internal h23;
    bytes32 internal testRoot;

    function setUp() public {
        drop = new TimeLockMerkleDropH02();
        l0 = _leaf(0, ALICE);
        l1 = _leaf(1, BOB);
        l2 = _leaf(2, CAROL);
        l3 = _leaf(3, DAVE);
        h01 = _hashPair(l0, l1);
        h23 = _hashPair(l2, l3);
        testRoot = _hashPair(h01, h23);
    }

    function _leaf(uint256 index, address account) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(index, account))));
    }

    /// @dev The test tree, with the owner's one-time declaration that its leaves are
    ///      OpenZeppelin-standard (index, account) entries. Entry 0 is the witness.
    function _useBound() internal {
        _useTestTree();
        vm.prank(OWNER);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount, 0, ALICE, _proof(0));
    }

    /// @dev The test tree, with the owner's one-time acceptance of unbound (bearer) leaves.
    function _useOpaque() internal {
        _useTestTree();
        vm.prank(OWNER);
        drop.acceptOpaqueLeaves();
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// @dev Replaces the baked-in root in the deployed runtime with the test tree's root.
    ///      Everything else is the deployed code, so success paths run on a real multi-leaf proof.
    function _useTestTree() internal {
        bytes memory code = address(drop).code;
        uint256 replaced;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly {
                word := mload(add(add(code, 32), i))
            }
            if (word == ROOT) {
                bytes32 r = testRoot;
                assembly {
                    mstore(add(add(code, 32), i), r)
                }
                ++replaced;
                i += 31;
            }
        }
        require(replaced > 0, "root not found in runtime");
        vm.etch(address(drop), code);
        require(drop.MERKLE_ROOT() == testRoot, "patch failed");
    }

    /// @dev Proof for leaf i of the test tree.
    function _proof(uint256 i) internal view returns (bytes32[] memory proof) {
        proof = new bytes32[](2);
        if (i == 0) (proof[0], proof[1]) = (l1, h23);
        else if (i == 1) (proof[0], proof[1]) = (l0, h23);
        else if (i == 2) (proof[0], proof[1]) = (l3, h01);
        else (proof[0], proof[1]) = (l2, h01);
    }

    function _leafAt(uint256 i) internal view returns (bytes32) {
        return i == 0 ? l0 : i == 1 ? l1 : i == 2 ? l2 : l3;
    }
}

contract Hour02ClaimsTest is Hour02Test {
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    function test_LaunchParametersAndInitialState() public view {
        assertEq(drop.owner(), OWNER);
        assertEq(drop.DROP_HOUR(), 2);
        assertEq(drop.UNLOCK_AT(), OPEN);
        assertEq(drop.EXPIRES_AT(), END);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 1 days);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.symbol(), "TLMD02");
        assertEq(drop.totalSupply(), 0);
        assertEq(uint8(drop.leafEncoding()), uint8(TimeLockMerkleDropH02.LeafEncoding.Unset));
        _assertUnused(0);
    }

    function test_DeploymentAtAnyTimePreservesLaunchOwner() public {
        uint64[5] memory times = [uint64(0), OPEN, END - 1, END, type(uint64).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            TimeLockMerkleDropH02 instance = new TimeLockMerkleDropH02{salt: bytes32(i)}();
            assertEq(instance.owner(), OWNER);
            assertEq(instance.isWindowOpen(), times[i] >= OPEN && times[i] < END);
        }
    }

    function test_TestTreeVerifiesOnlyItsLeaves() public {
        _useTestTree();
        for (uint256 i; i < 4; ++i) {
            assertTrue(drop.verifyLeaf(_leafAt(i), _proof(i)));
        }
        assertFalse(drop.verifyLeaf(_leaf(0, BOB), _proof(0)));
        assertFalse(drop.verifyLeaf(l0, _proof(1)));
    }

    function test_OneSecondBeforeUnlockRevertsBeforeCheckingProof() public {
        _useBound();
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(l0, _proof(0)));

        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(0, l0, _proof(0));
        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), new bytes32[](0));
        _assertUnused(0);
        assertFalse(drop.isLeafClaimed(l0));
    }

    function test_AtUnlockRecordsCallerAndEmitsAllFields() public {
        _useBound();
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(2, 0, ALICE, l0, OPEN);
        vm.prank(ALICE);
        drop.claim(0, l0, _proof(0));
        _assertClaim(0, ALICE, l0, OPEN);
        assertTrue(drop.isLeafClaimed(l0));
        assertEq(drop.totalSupply(), 0);
    }

    function test_ClaimRejectsAttachedEth() public {
        _useBound();
        vm.warp(OPEN);
        vm.deal(address(this), 1 wei);
        bytes memory callData = abi.encodeCall(drop.claim, (0, l0, _proof(0)));
        (bool success,) = address(drop).call{value: 1 wei}(callData);
        assertFalse(success);
        assertEq(address(drop).balance, 0);
        _assertUnused(0);
    }

    function test_LastSecondSucceedsThenExpiryTakesPriorityOverDuplicateAndProof() public {
        _useBound();
        vm.warp(END - 1);
        assertTrue(drop.isWindowOpen());
        vm.prank(BOB);
        drop.claim(1, l1, _proof(1));
        _assertClaim(1, BOB, l1, END - 1);

        vm.warp(END);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(l2, _proof(2)));
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(2, l2, _proof(2));
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(1, bytes32(0), new bytes32[](0));
        _assertClaim(1, BOB, l1, END - 1);
        _assertUnused(2);
    }

    function test_DuplicateRejectedEvenWithNewCallerAndInvalidProof() public {
        _useBound();
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(0, l0, _proof(0));
        vm.warp(OPEN + 1);
        vm.prank(BOB);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(0, l1, _proof(1));
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(0, bytes32(0), new bytes32[](0));
        _assertClaim(0, ALICE, l0, OPEN);
    }

    function test_ClaimedLeafCannotBeReplayedAtAnotherIndex() public {
        _useOpaque();
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(0, l0, _proof(0));
        vm.startPrank(BOB);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(1, l0, _proof(0));
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(type(uint256).max, l0, _proof(0));
        _assertUnused(1);
        drop.claim(1, l1, _proof(1));
        vm.stopPrank();
        _assertClaim(1, BOB, l1, OPEN);
    }

    function test_InvalidSiblingRevertsWithoutConsumingIndexOrLeaf() public {
        _useBound();
        vm.warp(OPEN);
        bytes32[] memory proof = _proof(0);
        proof[0] = keccak256("unexpected sibling");
        assertFalse(drop.verifyLeaf(l0, proof));
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.claim(0, l0, proof);
        _assertUnused(0);
        assertFalse(drop.isLeafClaimed(l0));
        vm.prank(ALICE);
        drop.claim(0, l0, _proof(0));
        _assertClaim(0, ALICE, l0, OPEN);
    }

    function test_PublicRootWithEmptyProofIsRejected() public {
        vm.warp(OPEN);
        vm.prank(OWNER);
        drop.acceptOpaqueLeaves();
        bytes32[] memory proof = new bytes32[](0);
        // verifyLeaf stays exactly MerkleProof.verify, but claim() refuses the degenerate path.
        assertTrue(drop.verifyLeaf(ROOT, proof));
        for (uint256 i; i < 12; ++i) {
            vm.prank(address(0xBAD));
            vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
            drop.claim(i, ROOT, proof);
            _assertUnused(i);
        }
        assertFalse(drop.isLeafClaimed(ROOT));
    }

    function test_TestRootWithEmptyProofIsRejected() public {
        _useOpaque();
        vm.warp(OPEN);
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.claim(4, testRoot, new bytes32[](0));
        _assertUnused(4);
    }

    function testFuzz_EvenOwnerCannotClaimOutsideWindow(uint64 timestamp) public {
        _useBound();
        vm.assume(timestamp < OPEN || timestamp >= END);
        vm.warp(timestamp);
        assertFalse(drop.isWindowOpen());
        vm.prank(OWNER);
        vm.expectRevert(
            timestamp < OPEN
                ? TimeLockMerkleDropH02.NotYetUnlocked.selector
                : TimeLockMerkleDropH02.DropExpired.selector
        );
        drop.claim(0, l0, _proof(0));
        _assertUnused(0);
    }

    function testFuzz_OpenWindowBitmapIsolation(uint256 index, uint32 offset, address claimant) public {
        _useOpaque();
        vm.assume(claimant != address(0));
        uint64 at = OPEN + (offset % (END - OPEN));
        vm.warp(at);
        assertTrue(drop.isWindowOpen());
        vm.prank(claimant);
        drop.claim(index, l0, _proof(0));

        // Flip a bit within the bucket, then cross into a different bucket at the same bit.
        _assertUnused(index ^ 1);
        _assertUnused(index ^ 256);
        drop.claim(index ^ 1, l1, _proof(1));
        drop.claim(index ^ 256, l2, _proof(2));
        _assertClaim(index, claimant, l0, at);
        _assertClaim(index ^ 1, address(this), l1, at);
        _assertClaim(index ^ 256, address(this), l2, at);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(index, l3, _proof(3));
    }

    function testFuzz_ForeignLeafRejected(uint256 index, bytes32 leaf, uint8 which) public {
        _useOpaque();
        uint256 i = which % 4;
        vm.assume(leaf != _leafAt(i));
        vm.warp(OPEN);
        assertFalse(drop.verifyLeaf(leaf, _proof(i)));
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.claim(index, leaf, _proof(i));
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.claim(index, leaf, new bytes32[](0));
        _assertUnused(index);
    }

    function _assertUnused(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedCaller, bytes32 expectedLeaf, uint64 expectedTime)
        private
        view
    {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedCaller);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, expectedTime);
        assertTrue(drop.isLeafClaimed(expectedLeaf));
    }
}

/// @notice The leaf rule: written once by the owner, checked against the tree, and then binding
///         every claim to (index, msg.sender).
contract Hour02LeafBindingTest is Hour02Test {
    event LeafEncodingSet(TimeLockMerkleDropH02.LeafEncoding encoding);

    address internal constant BAD = address(0xBAD);
    uint8 internal constant FIRST_BOUND = 2;
    uint8 internal constant LAST_BOUND = 10;

    /// @dev Written independently of the contract's leafFor, with abi.encodePacked for the packed forms.
    function _leafFor(uint8 e, uint256 index, address account) internal pure returns (bytes32) {
        if (e == 2) return keccak256(bytes.concat(keccak256(abi.encode(index, account))));
        if (e == 3) return keccak256(bytes.concat(keccak256(abi.encode(account, index))));
        if (e == 4) return keccak256(bytes.concat(keccak256(abi.encode(account))));
        if (e == 5) return keccak256(abi.encodePacked(index, account));
        if (e == 6) return keccak256(abi.encodePacked(account, index));
        if (e == 7) return keccak256(abi.encodePacked(account));
        if (e == 8) return keccak256(abi.encode(index, account));
        if (e == 9) return keccak256(abi.encode(account, index));
        if (e == 10) return keccak256(abi.encode(account));
        revert("not a bound encoding");
    }

    function _bindsIndex(uint8 e) internal pure returns (bool) {
        return e != 4 && e != 7 && e != 10;
    }

    /// @dev A fresh vault whose root is the four-entry tree built with encoding `e`.
    function _freshTree(uint8 e) internal {
        drop = new TimeLockMerkleDropH02();
        l0 = _leafFor(e, 0, ALICE);
        l1 = _leafFor(e, 1, BOB);
        l2 = _leafFor(e, 2, CAROL);
        l3 = _leafFor(e, 3, DAVE);
        h01 = _hashPair(l0, l1);
        h23 = _hashPair(l2, l3);
        testRoot = _hashPair(h01, h23);
        _useTestTree();
    }

    function _set(uint8 e, uint256 index, address account, bytes32[] memory proof) internal {
        vm.prank(OWNER);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding(e), index, account, proof);
    }

    function test_EnumValuesMatchDocumentedOrder() public pure {
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.Unset), 0);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.Opaque), 1);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount), 2);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.StandardAccountIndex), 3);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.StandardAccount), 4);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.PackedIndexAccount), 5);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.PackedAccountIndex), 6);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.PackedAccount), 7);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.PlainIndexAccount), 8);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.PlainAccountIndex), 9);
        assertEq(uint8(TimeLockMerkleDropH02.LeafEncoding.PlainAccount), 10);
    }

    function testFuzz_LeafForMatchesIndependentEncoding(uint256 index, address account) public {
        for (uint8 e = FIRST_BOUND; e <= LAST_BOUND; ++e) {
            assertEq(drop.leafFor(TimeLockMerkleDropH02.LeafEncoding(e), index, account), _leafFor(e, index, account));
        }
        vm.expectRevert(TimeLockMerkleDropH02.UnsupportedLeafEncoding.selector);
        drop.leafFor(TimeLockMerkleDropH02.LeafEncoding.Unset, index, account);
        vm.expectRevert(TimeLockMerkleDropH02.UnsupportedLeafEncoding.selector);
        drop.leafFor(TimeLockMerkleDropH02.LeafEncoding.Opaque, index, account);
    }

    function test_ClaimsWaitUntilOwnerWritesEncoding() public {
        // On the launch root, before anything is written.
        vm.warp(OPEN - 1);
        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH02.LeafEncodingNotSet.selector);
        drop.claim(0, ROOT, new bytes32[](0));

        // A genuine entry with a genuine path waits too, and nothing is consumed.
        _useTestTree();
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.LeafEncodingNotSet.selector);
        drop.claim(0, l0, _proof(0));
        assertFalse(drop.isClaimed(0));
        assertFalse(drop.isLeafClaimed(l0));

        // The owner may write the rule after the window has opened; claims start from then.
        vm.warp(OPEN + 1 hours);
        _set(2, 3, DAVE, _proof(3));
        vm.prank(ALICE);
        drop.claim(0, l0, _proof(0));
        assertTrue(drop.isClaimed(0));

        vm.warp(END);
        vm.prank(BOB);
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(1, l1, _proof(1));
    }

    function test_ExpiryIsReportedBeforeMissingEncoding() public {
        vm.warp(END);
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(0, ROOT, new bytes32[](0));
    }

    function test_OnlyOwnerWritesEncodingAndOnlyOnce() public {
        _useTestTree();
        vm.expectRevert(TimeLockMerkleDropH02.NotOwner.selector);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount, 0, ALICE, _proof(0));
        vm.expectRevert(TimeLockMerkleDropH02.NotOwner.selector);
        drop.acceptOpaqueLeaves();
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.NotOwner.selector);
        drop.acceptOpaqueLeaves();
        assertEq(uint8(drop.leafEncoding()), 0);

        vm.expectEmit(false, false, false, true, address(drop));
        emit LeafEncodingSet(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount);
        _set(2, 0, ALICE, _proof(0));
        assertEq(uint8(drop.leafEncoding()), 2);

        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.LeafEncodingAlreadySet.selector);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount, 1, BOB, _proof(1));
        vm.expectRevert(TimeLockMerkleDropH02.LeafEncodingAlreadySet.selector);
        drop.acceptOpaqueLeaves();
        vm.stopPrank();
        assertEq(uint8(drop.leafEncoding()), 2);
    }

    function test_OpaqueAcceptanceIsAlsoFinal() public {
        _useTestTree();
        vm.expectEmit(false, false, false, true, address(drop));
        emit LeafEncodingSet(TimeLockMerkleDropH02.LeafEncoding.Opaque);
        vm.prank(OWNER);
        drop.acceptOpaqueLeaves();
        assertEq(uint8(drop.leafEncoding()), 1);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.LeafEncodingAlreadySet.selector);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount, 0, ALICE, _proof(0));
        vm.expectRevert(TimeLockMerkleDropH02.LeafEncodingAlreadySet.selector);
        drop.acceptOpaqueLeaves();
        vm.stopPrank();
    }

    function test_SetterRefusesAnyRuleThatDoesNotReproduceTheTree() public {
        // Nothing made up reproduces an entry of the launch root.
        for (uint8 e = FIRST_BOUND; e <= LAST_BOUND; ++e) {
            vm.prank(OWNER);
            vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
            drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding(e), 0, OWNER, new bytes32[](0));
        }

        // The test tree is OpenZeppelin-standard (index, account): every other rule is refused.
        _useTestTree();
        bytes32[] memory proof = _proof(0);
        for (uint8 e = FIRST_BOUND + 1; e <= LAST_BOUND; ++e) {
            vm.prank(OWNER);
            vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
            drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding(e), 0, ALICE, proof);
        }
        // The right rule with a witness that is not an entry is refused as well.
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount, 1, ALICE, proof);
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount, 0, BOB, proof);
        // Unset and Opaque are not rules this function writes.
        vm.expectRevert(TimeLockMerkleDropH02.UnsupportedLeafEncoding.selector);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.Unset, 0, ALICE, proof);
        vm.expectRevert(TimeLockMerkleDropH02.UnsupportedLeafEncoding.selector);
        drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding.Opaque, 0, ALICE, proof);
        // A value outside the enum does not decode.
        (bool ok,) = address(drop)
            .call(abi.encodeWithSelector(drop.setLeafEncoding.selector, uint256(11), uint256(0), ALICE, proof));
        assertFalse(ok);
        vm.stopPrank();
        assertEq(uint8(drop.leafEncoding()), 0);

        // A failed attempt leaves the owner free to write the right one.
        _set(2, 0, ALICE, proof);
        assertEq(uint8(drop.leafEncoding()), 2);
    }

    /// @dev The independent review's three reproductions, on its own tree, now all revert.
    function test_CopiedClaimSiblingAndInternalNodeAreRefused() public {
        _useBound();
        vm.warp(OPEN);
        bytes32[] memory aliceProof = _proof(0);
        bytes32[] memory bobProof = new bytes32[](2);
        (bobProof[0], bobProof[1]) = (l0, h23); // built only from ALICE's calldata
        bytes32[] memory nodeProof = new bytes32[](1);
        nodeProof[0] = h23;

        vm.startPrank(BAD);
        // 1) Front-run: ALICE's (leaf, proof) copied to a free index and to her own.
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(777, l0, aliceProof);
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(0, l0, aliceProof);
        // 2) Sibling: BOB's entry, taken from ALICE's path.
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(1, l1, bobProof);
        // 3) Internal node with its shorter path.
        assertTrue(drop.verifyLeaf(h01, nodeProof));
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(2, h01, nodeProof);
        vm.stopPrank();
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(0, h01, nodeProof);

        // Nothing was consumed, and a holder cannot move their entry to another index.
        assertFalse(drop.isLeafClaimed(l0));
        assertFalse(drop.isLeafClaimed(l1));
        assertFalse(drop.isLeafClaimed(h01));
        assertFalse(drop.isClaimed(777));
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(5000, l0, aliceProof);

        // Both holders are recorded at their own index.
        vm.prank(ALICE);
        drop.claim(0, l0, aliceProof);
        vm.prank(BOB);
        drop.claim(1, l1, bobProof);
        (address c0,,) = drop.claimRecord(0);
        (address c1,,) = drop.claimRecord(1);
        assertEq(c0, ALICE);
        assertEq(c1, BOB);
    }

    function test_EveryBoundEncodingClaimsAtBothWindowEdges() public {
        for (uint8 e = FIRST_BOUND; e <= LAST_BOUND; ++e) {
            _freshTree(e);
            // Each tree accepts its own rule and no other.
            for (uint8 other = FIRST_BOUND; other <= LAST_BOUND; ++other) {
                if (other == e) continue;
                vm.prank(OWNER);
                vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
                drop.setLeafEncoding(TimeLockMerkleDropH02.LeafEncoding(other), 2, CAROL, _proof(2));
            }
            _set(e, 2, CAROL, _proof(2));

            vm.warp(OPEN - 1);
            vm.prank(ALICE);
            vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
            drop.claim(0, l0, _proof(0));

            vm.warp(OPEN);
            vm.prank(BAD);
            vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
            drop.claim(0, l0, _proof(0));
            if (_bindsIndex(e)) {
                vm.prank(ALICE);
                vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
                drop.claim(1, l0, _proof(0));
            }
            vm.prank(ALICE);
            drop.claim(0, l0, _proof(0));
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
            assertEq(claimant, ALICE);
            assertEq(leaf, l0);
            assertEq(claimedAt, OPEN);
            vm.prank(ALICE);
            vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
            drop.claim(0, l0, _proof(0));

            vm.warp(END - 1);
            vm.prank(DAVE);
            drop.claim(3, l3, _proof(3));
            (claimant,, claimedAt) = drop.claimRecord(3);
            assertEq(claimant, DAVE);
            assertEq(claimedAt, END - 1);

            vm.warp(END);
            vm.prank(BOB);
            vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
            drop.claim(1, l1, _proof(1));
        }
    }

    function test_AccountOnlyEncodingRecordsEachHolderOnceAtAnIndexTheyChoose() public {
        _freshTree(7);
        _set(7, 0, BOB, _proof(1));
        vm.warp(OPEN);
        vm.prank(BAD);
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(42, l0, _proof(0));
        vm.startPrank(ALICE);
        drop.claim(42, l0, _proof(0));
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(43, l0, _proof(0));
        vm.stopPrank();
        vm.startPrank(BOB);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(42, l1, _proof(1));
        drop.claim(43, l1, _proof(1));
        vm.stopPrank();
        (address c42,,) = drop.claimRecord(42);
        (address c43,,) = drop.claimRecord(43);
        assertEq(c42, ALICE);
        assertEq(c43, BOB);
    }

    function test_SingleEntryTreeIsClaimableOnlyByItsHolder() public {
        testRoot = _leafFor(2, 7, ALICE);
        _useTestTree();
        bytes32[] memory empty = new bytes32[](0);
        _set(2, 7, ALICE, empty);
        vm.warp(OPEN);
        vm.prank(BAD);
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(7, testRoot, empty);
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(8, testRoot, empty);
        vm.prank(ALICE);
        drop.claim(7, testRoot, empty);
        (address claimant,,) = drop.claimRecord(7);
        assertEq(claimant, ALICE);
    }

    /// @dev What the owner accepts by calling acceptOpaqueLeaves(): stated here so it stays stated.
    function test_OpaqueLeavesAreBearerTicketsFirstSubmitterWins() public {
        _useOpaque();
        vm.warp(OPEN);
        bytes32[] memory nodeProof = new bytes32[](1);
        nodeProof[0] = h23;
        vm.startPrank(BAD);
        drop.claim(777, l0, _proof(0));
        drop.claim(2, h01, nodeProof);
        vm.stopPrank();
        (address claimant,,) = drop.claimRecord(777);
        assertEq(claimant, BAD);
        // The entry's intended holder has no index left for that leaf.
        vm.startPrank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(0, l0, _proof(0));
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(5000, l0, _proof(0));
        vm.stopPrank();
        assertFalse(drop.isClaimed(0));
    }

    function _one(bytes32 sibling) internal pure returns (bytes32[] memory proof) {
        proof = new bytes32[](1);
        proof[0] = sibling;
    }

    function _assertRecord(uint256 index, address expectedCaller, bytes32 expectedLeaf, uint64 expectedTime)
        internal
        view
    {
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedCaller);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, expectedTime);
    }

    /// @dev A two-entry tree: l0 is (index, holder) and l1 is (index ^ 256, BOB).
    function testFuzz_BoundClaimOnlyByNamedCallerAtNamedIndex(
        uint256 index,
        address holder,
        address other,
        uint32 offset,
        uint8 encodingSeed
    ) public {
        uint8 e = FIRST_BOUND + (encodingSeed % (LAST_BOUND - FIRST_BOUND + 1));
        vm.assume(holder != BOB && other != BOB && other != holder);
        l0 = _leafFor(e, index, holder);
        l1 = _leafFor(e, index ^ 256, BOB);
        testRoot = _hashPair(l0, l1);
        _useTestTree();
        _set(e, index ^ 256, BOB, _one(l0));

        uint64 at = OPEN + (offset % (END - OPEN));
        vm.warp(at);
        vm.startPrank(other);
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(index, l0, _one(l1));
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(index ^ 256, l1, _one(l0));
        vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
        drop.claim(index ^ 1, l0, _one(l1));
        vm.stopPrank();
        if (_bindsIndex(e)) {
            vm.prank(holder);
            vm.expectRevert(TimeLockMerkleDropH02.LeafNotBoundToCaller.selector);
            drop.claim(index ^ 1, l0, _one(l1));
        }

        vm.prank(holder);
        drop.claim(index, l0, _one(l1));
        vm.prank(BOB);
        drop.claim(index ^ 256, l1, _one(l0));
        _assertRecord(index, holder, l0, at);
        _assertRecord(index ^ 256, BOB, l1, at);
        assertFalse(drop.isClaimed(index ^ 1));
        vm.prank(holder);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(index ^ 1, l0, _one(l1));
    }
}

contract Hour02SweepTest is Hour02Test {
    event Swept(address indexed to, uint256 amount);

    function test_OnlyOwnerCanSweepStartingAtExpiry() public {
        vm.warp(OPEN - 1);
        vm.deal(address(this), 1 ether);
        (bool funded,) = address(drop).call{value: 1 ether}("");
        assertTrue(funded);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.DropNotExpired.selector);
        drop.sweepAfterExpiry(payable(ALICE));

        _useBound();
        vm.warp(END - 1);
        vm.prank(ALICE);
        drop.claim(0, l0, _proof(0));
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.DropNotExpired.selector);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(address(drop).balance, 1 ether);

        vm.warp(END);
        vm.expectRevert(TimeLockMerkleDropH02.NotOwner.selector);
        drop.sweepAfterExpiry(payable(ALICE)); // The deployer has no privilege.
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.NotOwner.selector);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(address(drop).balance, 1 ether);

        uint256 beforeBalance = ALICE.balance;
        vm.expectEmit(true, false, false, true, address(drop));
        emit Swept(ALICE, 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(ALICE.balance, beforeBalance + 1 ether);
        assertEq(address(drop).balance, 0);
        assertTrue(drop.isClaimed(0));
    }

    function test_UnsafeOrRejectingRecipientPreservesBalanceForRetry() public {
        vm.warp(END + 1);
        vm.deal(address(drop), 2 ether);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH02.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        vm.expectRevert(TimeLockMerkleDropH02.SweepFailed.selector);
        drop.sweepAfterExpiry(payable(address(this))); // No payable receive function.
        assertEq(address(drop).balance, 2 ether);
        drop.sweepAfterExpiry(payable(BOB));
        vm.stopPrank();
        assertEq(BOB.balance, 2 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_SweepBlocksReentrancyEvenFromOwner() public {
        // Give the fixed owner a callback in this test so access control cannot mask a missing guard.
        vm.etch(OWNER, type(ReenteringOwner).runtimeCode);
        vm.deal(address(drop), 1 ether);
        vm.warp(END);
        uint256 beforeBalance = OWNER.balance;
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertEq(ReenteringOwner(payable(OWNER)).nestedError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(OWNER.balance, beforeBalance + 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function testFuzz_EmptySweepAndLaterDeposits(uint96 first, uint96 second) public {
        vm.warp(END);
        vm.startPrank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
        vm.deal(address(drop), first);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(address(drop).balance, 0);
        vm.deal(address(drop), second);
        drop.sweepAfterExpiry(payable(ALICE));
        vm.stopPrank();
        assertEq(ALICE.balance, uint256(first) + second);
        assertEq(address(drop).balance, 0);
    }
}

contract ReenteringOwner {
    bytes4 public nestedError;

    receive() external payable {
        TimeLockMerkleDropH02 drop = TimeLockMerkleDropH02(payable(msg.sender));
        try drop.sweepAfterExpiry(payable(address(this))) {
            revert("nested sweep succeeded");
        } catch (bytes memory reason) {
            nestedError = bytes4(reason);
        }
    }
}
