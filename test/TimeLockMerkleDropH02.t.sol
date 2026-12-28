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

    TimeLockMerkleDropH02 internal drop;

    function setUp() public {
        drop = new TimeLockMerkleDropH02();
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

    function test_OneSecondBeforeUnlockRevertsBeforeCheckingProof() public {
        vm.warp(OPEN - 1);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));

        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH02.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), new bytes32[](0));
        _assertUnused(0);
    }

    function test_AtUnlockRecordsCallerAndEmitsAllFields() public {
        vm.warp(OPEN);
        assertTrue(drop.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(2, 0, ALICE, ROOT, OPEN);
        vm.prank(ALICE);
        drop.claim(0, ROOT, new bytes32[](0));
        _assertClaim(0, ALICE, OPEN);
        assertEq(drop.totalSupply(), 0);
    }

    function test_ClaimRejectsAttachedEth() public {
        vm.warp(OPEN);
        vm.deal(address(this), 1 wei);
        bytes memory callData = abi.encodeCall(drop.claim, (0, ROOT, new bytes32[](0)));
        (bool success,) = address(drop).call{value: 1 wei}(callData);
        assertFalse(success);
        assertEq(address(drop).balance, 0);
        _assertUnused(0);
    }

    function test_LastSecondSucceedsThenExpiryTakesPriorityOverDuplicateAndProof() public {
        vm.warp(END - 1);
        assertTrue(drop.isWindowOpen());
        vm.prank(BOB);
        drop.claim(256, ROOT, new bytes32[](0));
        _assertClaim(256, BOB, END - 1);

        vm.warp(END);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(ROOT, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(257, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH02.DropExpired.selector);
        drop.claim(256, bytes32(0), new bytes32[](0));
        _assertClaim(256, BOB, END - 1);
        _assertUnused(257);
    }

    function test_DuplicateRejectedEvenWithNewCallerAndInvalidProof() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(7, ROOT, new bytes32[](0));
        vm.warp(OPEN + 1);
        vm.prank(BOB);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(7, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(7, bytes32(0), new bytes32[](0));
        _assertClaim(7, ALICE, OPEN);
    }

    function test_InvalidSiblingRevertsWithoutConsumingIndex() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("unexpected sibling");
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH02.InvalidProof.selector);
        drop.claim(42, ROOT, proof);
        _assertUnused(42);
        drop.claim(42, ROOT, new bytes32[](0));
        _assertClaim(42, address(this), OPEN);
    }

    function test_EmptyProofForRootIsReusableByAnyoneAcrossDistinctIndices() public {
        // The exact raw-leaf verifier has no index, sender or required path length.
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](0);
        assertTrue(drop.verifyLeaf(ROOT, proof));
        vm.prank(ALICE);
        drop.claim(255, ROOT, proof);
        _assertUnused(254);
        _assertUnused(256);
        _assertUnused(type(uint256).max);
        vm.prank(BOB);
        drop.claim(256, ROOT, proof);
        vm.prank(BOB);
        drop.claim(type(uint256).max, ROOT, proof);
        _assertClaim(255, ALICE, OPEN);
        _assertClaim(256, BOB, OPEN);
        _assertClaim(type(uint256).max, BOB, OPEN);
    }

    function testFuzz_EvenOwnerCannotClaimOutsideWindow(uint64 timestamp) public {
        vm.assume(timestamp < OPEN || timestamp >= END);
        vm.warp(timestamp);
        assertFalse(drop.isWindowOpen());
        vm.prank(OWNER);
        vm.expectRevert(
            timestamp < OPEN
                ? TimeLockMerkleDropH02.NotYetUnlocked.selector
                : TimeLockMerkleDropH02.DropExpired.selector
        );
        drop.claim(0, ROOT, new bytes32[](0));
        _assertUnused(0);
    }

    function testFuzz_OpenWindowBitmapIsolation(uint256 index, uint32 offset, address claimant) public {
        vm.assume(claimant != address(0));
        uint64 at = OPEN + (offset % (END - OPEN));
        vm.warp(at);
        assertTrue(drop.isWindowOpen());
        vm.prank(claimant);
        drop.claim(index, ROOT, new bytes32[](0));

        // Flip a bit within the bucket, then cross into a different bucket at the same bit.
        _assertUnused(index ^ 1);
        _assertUnused(index ^ 256);
        drop.claim(index ^ 1, ROOT, new bytes32[](0));
        drop.claim(index ^ 256, ROOT, new bytes32[](0));
        _assertClaim(index, claimant, at);
        _assertClaim(index ^ 1, address(this), at);
        _assertClaim(index ^ 256, address(this), at);
        vm.expectRevert(TimeLockMerkleDropH02.AlreadyClaimed.selector);
        drop.claim(index, ROOT, new bytes32[](0));
    }

    function testFuzz_EmptyProofRejectsEveryOtherLeaf(uint256 index, bytes32 leaf) public {
        vm.assume(leaf != ROOT);
        vm.warp(OPEN);
        assertFalse(drop.verifyLeaf(leaf, new bytes32[](0)));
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

    function _assertClaim(uint256 index, address expectedCaller, uint64 expectedTime) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedCaller);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, expectedTime);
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

        vm.warp(END - 1);
        vm.prank(ALICE);
        drop.claim(4, ROOT, new bytes32[](0));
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
        assertTrue(drop.isClaimed(4));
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
