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
        _useTestTree();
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
        _useTestTree();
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
        _useTestTree();
        vm.warp(OPEN);
        vm.deal(address(this), 1 wei);
        bytes memory callData = abi.encodeCall(drop.claim, (0, l0, _proof(0)));
        (bool success,) = address(drop).call{value: 1 wei}(callData);
        assertFalse(success);
        assertEq(address(drop).balance, 0);
        _assertUnused(0);
    }

    function test_LastSecondSucceedsThenExpiryTakesPriorityOverDuplicateAndProof() public {
        _useTestTree();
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
        _useTestTree();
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
        _useTestTree();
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
        _useTestTree();
        vm.warp(OPEN);
        bytes32[] memory proof = _proof(0);
        proof[0] = keccak256("unexpected sibling");
        assertFalse(drop.verifyLeaf(l0, proof));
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
        _useTestTree();
        vm.warp(OPEN);
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.claim(4, testRoot, new bytes32[](0));
        _assertUnused(4);
    }

    function testFuzz_EvenOwnerCannotClaimOutsideWindow(uint64 timestamp) public {
        _useTestTree();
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
        _useTestTree();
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
        _useTestTree();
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

        _useTestTree();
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
