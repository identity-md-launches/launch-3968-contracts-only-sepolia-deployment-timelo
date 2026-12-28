// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestTree} from "./utils/TestTree.sol";
import {TimeLockMerkleDropH02} from "../src/TimeLockMerkleDropH02.sol";

/// @dev A recipient that refuses ETH, so failed sweeps are part of the sequences.
contract RejectingRecipient {
    receive() external payable {
        revert("no thanks");
    }
}

/// @notice Drives the drop with forward-only time, several claimants, deposits and sweeps.
///         Every call predicts its outcome from the brief and counts any disagreement.
contract DropHandler is TestTree {
    uint64 internal constant OPEN = 1798657200;
    uint64 internal constant END = 1798743600;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH02 public immutable drop;
    RejectingRecipient public immutable rejecter;

    uint64 public time;
    address[] public actors;
    uint256[] public indices;
    address payable[] public recipients;

    mapping(uint256 => bool) public ghostClaimed;
    mapping(uint256 => address) public ghostClaimant;
    mapping(uint256 => uint64) public ghostClaimedAt;
    mapping(uint256 => bytes32) public ghostLeaf;
    mapping(bytes32 => bool) public ghostLeafUsed;

    uint256 public ghostDeposited;
    uint256 public ghostSwept;
    uint256 public ghostSweptBeforeExpiry;
    uint256 public ghostClaims;
    uint256 public ghostClaimsOutsideWindow;
    uint256 public ghostMismatches;
    uint256 public ghostReceivedByRecipients;
    uint256 public ghostSuccessfulSweeps;
    uint256 public ghostFailedClaims;

    constructor(TimeLockMerkleDropH02 drop_) {
        drop = drop_;
        rejecter = new RejectingRecipient();
        time = OPEN - 2 hours;

        actors.push(address(0xA11CE));
        actors.push(address(0xB0B));
        actors.push(address(0xCA401));
        actors.push(OWNER);

        indices.push(0);
        indices.push(1);
        indices.push(255);
        indices.push(256);
        indices.push(257);
        indices.push(1 << 128);
        indices.push(type(uint256).max);

        recipients.push(payable(address(0xD0D0)));
        recipients.push(payable(address(0xE0E0)));
        recipients.push(payable(address(0)));
        recipients.push(payable(address(drop_)));
        recipients.push(payable(address(rejecter)));
    }

    function indexCount() external view returns (uint256) {
        return indices.length;
    }

    function warp(uint256 step) external {
        time += uint64(bound(step, 0, 3 hours));
        vm.warp(time);
    }

    /// @dev Lands exactly on a boundary when it is still ahead, so every edge is visited.
    function warpToEdge(uint256 seed) external {
        uint64[5] memory edges = [OPEN - 1, OPEN, END - 1, END, END + 1];
        uint64 target = edges[seed % edges.length];
        if (target > time) time = target;
        vm.warp(time);
    }

    /// @dev Half the calls carry a leaf's own path; the rest a broken path or a leaf it is not for.
    function claim(uint256 actorSeed, uint256 indexSeed, uint256 leafSeed, uint8 kind, bytes32 noise) external {
        vm.warp(time);
        address actor = actors[actorSeed % actors.length];
        uint256 index = indices[indexSeed % indices.length];
        uint256 i = leafSeed % LEAVES;
        bytes32 leaf = _leaf(i);
        bytes32[] memory proof = _proof(i);
        kind %= 8;
        if (kind == 4) proof[uint256(noise) % 3] ^= bytes32(uint256(1) << (uint256(noise) >> 248));
        else if (kind == 5) proof = _proof(i ^ 1);
        else if (kind == 6) (leaf, proof) = (TREE_ROOT, new bytes32[](0));
        else if (kind == 7) leaf = keccak256(abi.encode("not in the tree", noise));

        bytes4 expected;
        if (time < OPEN) expected = TimeLockMerkleDropH02.NotYetUnlocked.selector;
        else if (time >= END) expected = TimeLockMerkleDropH02.DropExpired.selector;
        else if (ghostClaimed[index] || ghostLeafUsed[leaf]) expected = TimeLockMerkleDropH02.AlreadyClaimed.selector;
        else if (kind >= 4) expected = TimeLockMerkleDropH02.InvalidProof.selector;

        vm.prank(actor);
        try drop.claim(index, leaf, proof) {
            if (expected != bytes4(0)) ghostMismatches++;
            if (time < OPEN || time >= END) ghostClaimsOutsideWindow++;
            ghostClaimed[index] = true;
            ghostClaimant[index] = actor;
            ghostClaimedAt[index] = time;
            ghostLeaf[index] = leaf;
            ghostLeafUsed[leaf] = true;
            ghostClaims++;
        } catch (bytes memory reason) {
            if (expected == bytes4(0) || bytes4(reason) != expected) ghostMismatches++;
            ghostFailedClaims++;
        }
    }

    function deposit(uint256 actorSeed, uint256 amount) external {
        vm.warp(time);
        address actor = actors[actorSeed % actors.length];
        amount = bound(amount, 1, 100 ether);
        vm.deal(actor, actor.balance + amount);
        vm.prank(actor);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) ghostMismatches++;
        else ghostDeposited += amount;
    }

    function sweep(uint256 callerSeed, uint256 recipientSeed) external {
        vm.warp(time);
        address caller = actors[callerSeed % actors.length];
        address payable to = recipients[recipientSeed % recipients.length];
        uint256 held = address(drop).balance;

        bytes4 expected;
        if (caller != OWNER) expected = TimeLockMerkleDropH02.NotOwner.selector;
        else if (time < END) expected = TimeLockMerkleDropH02.DropNotExpired.selector;
        else if (to == address(0) || to == address(drop)) expected = TimeLockMerkleDropH02.InvalidRecipient.selector;
        else if (held != 0 && to == address(rejecter)) expected = TimeLockMerkleDropH02.SweepFailed.selector;

        uint256 toBefore = to.balance;
        vm.prank(caller);
        try drop.sweepAfterExpiry(to) {
            if (expected != bytes4(0)) ghostMismatches++;
            if (time < END) ghostSweptBeforeExpiry += held;
            ghostSwept += held;
            ghostReceivedByRecipients += to.balance - toBefore;
            ghostSuccessfulSweeps++;
        } catch (bytes memory reason) {
            if (expected == bytes4(0) || bytes4(reason) != expected) ghostMismatches++;
        }
    }
}

contract Hour02InvariantTest is TestTree {
    uint64 internal constant OPEN = 1798657200;
    uint64 internal constant END = 1798743600;

    TimeLockMerkleDropH02 internal drop;
    DropHandler internal handler;

    function setUp() public {
        drop = _deployWithTestTree();
        handler = new DropHandler(drop);
        vm.warp(handler.time());

        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = DropHandler.warp.selector;
        selectors[1] = DropHandler.warpToEdge.selector;
        selectors[2] = DropHandler.claim.selector;
        selectors[3] = DropHandler.deposit.selector;
        selectors[4] = DropHandler.sweep.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// forge-config: default.invariant.runs = 256
    function invariant_EveryCallMatchesTheBrief() public view {
        assertEq(handler.ghostMismatches(), 0, "an outcome differed from the brief");
    }

    /// forge-config: default.invariant.runs = 256
    function invariant_BalanceEqualsDepositsLessSweeps() public view {
        assertEq(address(drop).balance, handler.ghostDeposited() - handler.ghostSwept());
        assertEq(handler.ghostReceivedByRecipients(), handler.ghostSwept(), "swept ETH went missing");
    }

    /// forge-config: default.invariant.runs = 256
    function invariant_NoEthLeavesBeforeExpiry() public view {
        assertEq(handler.ghostSweptBeforeExpiry(), 0);
        if (handler.time() < END) assertEq(address(drop).balance, handler.ghostDeposited());
    }

    /// forge-config: default.invariant.runs = 256
    function invariant_NoClaimOutsideWindow() public view {
        assertEq(handler.ghostClaimsOutsideWindow(), 0);
    }

    /// forge-config: default.invariant.runs = 256
    function invariant_RecordsAreFirstWriterAndNeverChange() public view {
        uint256 claimed;
        uint256 n = handler.indexCount();
        for (uint256 i; i < n; ++i) {
            uint256 index = handler.indices(i);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            bool expected = handler.ghostClaimed(index);
            assertEq(drop.isClaimed(index), expected, "bitmap disagrees with history");
            if (expected) {
                claimed++;
                assertEq(claimant, handler.ghostClaimant(index), "claimant overwritten");
                assertEq(leaf, handler.ghostLeaf(index), "leaf overwritten");
                assertTrue(drop.isLeafClaimed(leaf));
                assertEq(claimedAt, handler.ghostClaimedAt(index), "claim time overwritten");
                assertGe(claimedAt, OPEN);
                assertLt(claimedAt, END);
            } else {
                assertEq(claimant, address(0));
                assertEq(leaf, bytes32(0));
                assertEq(claimedAt, 0);
            }
            // Neighbours outside the pool are never touched.
            if (index != 2) assertFalse(drop.isClaimed(2));
        }
        assertEq(claimed, handler.ghostClaims(), "one index claimed twice");

        uint256 leavesUsed;
        for (uint256 i; i < LEAVES; ++i) {
            if (drop.isLeafClaimed(_leaf(i))) leavesUsed++;
        }
        assertEq(leavesUsed, claimed, "a record without its own tree leaf");
    }

    /// forge-config: default.invariant.runs = 256
    function invariant_ViewsAreFixed() public view {
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.symbol(), "TLMD02");
        assertEq(drop.UNLOCK_AT(), OPEN);
        assertEq(drop.EXPIRES_AT(), END);
        assertEq(drop.MERKLE_ROOT(), TREE_ROOT);
        assertEq(drop.isWindowOpen(), block.timestamp >= OPEN && block.timestamp < END);
    }

    /// @dev The handler's claim really succeeds, and every kind of broken claim really fails.
    function test_HandlerReachesSuccessAndEachRefusal() public {
        handler.claim(0, 0, 0, 0, 0);
        assertEq(handler.ghostFailedClaims(), 1, "locked");
        handler.warpToEdge(1);
        assertEq(handler.time(), OPEN);
        for (uint8 kind = 4; kind < 8; ++kind) {
            handler.claim(0, 0, 0, kind, bytes32(uint256(1)));
        }
        assertEq(handler.ghostFailedClaims(), 5, "broken paths");
        for (uint256 i; i < handler.indexCount(); ++i) {
            handler.claim(i, i, i, 0, 0);
        }
        assertEq(handler.ghostClaims(), handler.indexCount(), "every index claimed");
        handler.claim(1, 0, 7, 0, 0);
        assertEq(handler.ghostFailedClaims(), 6, "used index");
        assertEq(handler.ghostMismatches(), 0);
        invariant_RecordsAreFirstWriterAndNeverChange();
    }
}
