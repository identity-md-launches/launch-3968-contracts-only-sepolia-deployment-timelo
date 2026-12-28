// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {TimeLockMerkleDropH02} from "../src/TimeLockMerkleDropH02.sol";

/// @notice Edges the first suite pins at single points, fuzzed across their whole range.
contract Hour02BoundaryTest is Test {
    uint64 internal constant OPEN = 1798657200;
    uint64 internal constant END = 1798743600;
    bytes32 internal constant ROOT = 0x2789c1024f4c00c579c435adf278769e2c8b386d15c0f19fdaf6175cc9311923;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address internal constant ALICE = address(0xA11CE);

    TimeLockMerkleDropH02 internal drop;

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    function setUp() public {
        drop = new TimeLockMerkleDropH02();
    }

    function _empty() private pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    // ---------------------------------------------------------------- claim window

    function test_BriefEdgesInOneSequence() public {
        vm.warp(OPEN - 1);
        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(1, ROOT, _empty());

        vm.warp(OPEN);
        drop.claim(1, ROOT, _empty());

        vm.warp(END - 1);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(1, ROOT, _empty());
        drop.claim(2, ROOT, _empty());

        vm.warp(END);
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(3, ROOT, _empty());

        (,, uint64 first) = drop.claimRecord(1);
        (,, uint64 second) = drop.claimRecord(2);
        assertEq(first, OPEN);
        assertEq(second, END - 1);
        assertFalse(drop.isClaimed(3));
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_AnyTimeBeforeUnlockReverts(uint256 t, uint256 index, address caller) public {
        uint64 at = uint64(bound(t, 0, OPEN - 1));
        vm.warp(at);
        assertFalse(drop.isWindowOpen());
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(index, ROOT, _empty());
        assertFalse(drop.isClaimed(index));
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_AnyTimeFromExpiryReverts(uint256 t, uint256 index, address caller) public {
        uint64 at = uint64(bound(t, END, type(uint64).max));
        vm.warp(at);
        assertFalse(drop.isWindowOpen());
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(index, ROOT, _empty());
        assertFalse(drop.isClaimed(index));
    }

    /// @dev Beyond uint64: the expiry check still wins, nothing is truncated into a past time.
    function testFuzz_TimestampsAboveUint64StillExpired(uint256 t) public {
        t = bound(t, uint256(type(uint64).max) + 1, type(uint256).max);
        vm.warp(t);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(0, ROOT, _empty());
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_AnySecondInWindowClaimsOnceAndRecordsExactly(uint256 t, uint256 index, address caller) public {
        uint64 at = uint64(bound(t, OPEN, END - 1));
        vm.warp(at);
        assertTrue(drop.isWindowOpen());

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(2, index, caller, ROOT, at);
        vm.prank(caller);
        drop.claim(index, ROOT, _empty());

        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, caller);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, at);
        assertTrue(drop.isClaimed(index));

        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(index, ROOT, _empty());
        (claimant,,) = drop.claimRecord(index);
        assertEq(claimant, caller);
    }

    /// @dev Exactly one event and one changed bitmap bit per claim.
    function test_ClaimEmitsExactlyOneLog() public {
        vm.warp(OPEN);
        vm.recordLogs();
        vm.prank(ALICE);
        drop.claim(300, ROOT, _empty());
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], DropClaimed.selector);
        assertEq(logs[0].topics[1], bytes32(uint256(2)));
        assertEq(logs[0].topics[2], bytes32(uint256(300)));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(ALICE))));
        assertEq(logs[0].data, abi.encode(ROOT, uint64(OPEN)));
        for (uint256 i = 256; i < 512; ++i) {
            assertEq(drop.isClaimed(i), i == 300);
        }
    }

    /// forge-config: default.fuzz.runs = 500
    function testFuzz_NonEmptyProofsForRootAreRejected(bytes32 sibling, uint256 index) public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = sibling;
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.claim(index, ROOT, proof);
        assertFalse(drop.isClaimed(index));
    }

    function test_InvalidProofOutsideWindowReportsTimeFirst() public {
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = keccak256("a");
        proof[1] = keccak256("b");
        vm.warp(OPEN - 1);
        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(0, bytes32(uint256(1)), proof);
        vm.warp(END);
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(0, bytes32(uint256(1)), proof);
    }

    function test_RecordsSurviveExpiryAndSweep() public {
        vm.warp(OPEN + 1);
        vm.prank(ALICE);
        drop.claim(9, ROOT, _empty());
        vm.deal(address(drop), 1 ether);
        vm.warp(END + 365 days);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(9);
        assertEq(claimant, ALICE);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, OPEN + 1);
        assertTrue(drop.isClaimed(9));
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(10, ROOT, _empty());
    }

    // ---------------------------------------------------------------- sweep gating

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_NonOwnerNeverSweeps(address caller, uint256 t, uint96 amount) public {
        vm.assume(caller != OWNER);
        vm.warp(bound(t, 0, type(uint64).max));
        vm.deal(address(drop), amount);
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH02.NotOwner.selector);
        drop.sweepAfterExpiry(payable(caller));
        assertEq(address(drop).balance, amount);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_OwnerCannotSweepBeforeExpiry(uint256 t, uint96 amount) public {
        uint64 at = uint64(bound(t, 0, END - 1));
        vm.warp(at);
        vm.deal(address(drop), amount);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.DropNotExpired.selector);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(address(drop).balance, amount);
        assertEq(ALICE.balance, 0);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_OwnerSweepsWholeBalanceFromExpiry(uint256 t, uint256 amount) public {
        uint64 at = uint64(bound(t, END, type(uint64).max));
        amount = bound(amount, 1, type(uint128).max);
        vm.warp(at);
        vm.deal(address(drop), amount);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(ALICE.balance, amount);
        assertEq(address(drop).balance, 0);
    }

    function test_SweepAtExpiryMinusOneThenAtExpiry() public {
        vm.deal(address(drop), 5 wei);
        vm.warp(END - 1);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.DropNotExpired.selector);
        drop.sweepAfterExpiry(payable(ALICE));
        vm.warp(END);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(ALICE.balance, 5 wei);
    }

    function test_NonOwnerCheckedBeforeExpiryAndRecipient() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        vm.expectRevert(TimeLockMerkleDropH02.NotOwner.selector);
        drop.sweepAfterExpiry(payable(address(0)));
    }

    function test_EmptySweepEmitsNothing() public {
        vm.warp(END);
        vm.recordLogs();
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_InvalidRecipientRejectedEvenWithEmptyBalance() public {
        vm.warp(END);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH02.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH02.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        vm.stopPrank();
    }

    function test_SweepRejectsAttachedEth() public {
        vm.warp(END);
        vm.deal(OWNER, 1 ether);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{value: 1 ether}(abi.encodeCall(drop.sweepAfterExpiry, (payable(ALICE))));
        assertFalse(ok);
        assertEq(OWNER.balance, 1 ether);
    }

    function test_UnknownSelectorReverts() public {
        vm.deal(address(this), 1 wei);
        (bool ok,) = address(drop).call{value: 1 wei}(hex"deadbeef");
        assertFalse(ok);
        (ok,) = address(drop).call(hex"deadbeef");
        assertFalse(ok);
    }
}
