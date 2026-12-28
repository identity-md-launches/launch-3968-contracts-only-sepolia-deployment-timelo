// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestTree} from "./utils/TestTree.sol";
import {TimeLockMerkleDropH02} from "../src/TimeLockMerkleDropH02.sol";

/// @notice Starts from the launch state (no leaf rule) over a tree of (index, account) entries and
///         mixes rule writes, claims and time. Every call predicts its outcome.
contract BindingHandler is TestTree {
    uint64 internal constant OPEN = 1798657200;
    uint64 internal constant END = 1798743600;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint8 internal constant UNSET = 0;
    uint8 internal constant OPAQUE = 1;
    uint8 internal constant BOUND = 2; // StandardIndexAccount

    TimeLockMerkleDropH02 public immutable drop;
    uint64 public time = OPEN - 2 hours;
    bytes32 public immutable root;

    address[4] public actors = [address(0xA11CE), address(0xB0B), address(0xCA401), OWNER];
    uint256[8] public indices = [0, 1, 2, 255, 256, 257, 1 << 128, type(uint256).max];

    uint8 public ghostRule;
    mapping(uint256 => address) public ghostClaimant;
    mapping(uint256 => bytes32) public ghostLeaf;
    mapping(uint256 => uint64) public ghostClaimedAt;
    mapping(bytes32 => bool) public ghostLeafUsed;
    uint256 public ghostClaims;
    uint256 public ghostRefusals;
    uint256 public ghostMismatches;

    constructor() {
        root = _entryNode(3, 0);
        drop = _deployWithRoot(root);
    }

    /// @dev Entry i belongs to actor i % 4 and to no one else.
    function holder(uint256 i) public view returns (address) {
        return actors[i % 4];
    }

    function entryLeaf(uint256 i) public view returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(indices[i], holder(i)))));
    }

    function _entryNode(uint256 level, uint256 i) internal view returns (bytes32) {
        if (level == 0) return entryLeaf(i);
        bytes32 a = _entryNode(level - 1, 2 * i);
        bytes32 b = _entryNode(level - 1, 2 * i + 1);
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// @dev The siblings of node `i` of `level`, up to the root.
    function _path(uint256 level, uint256 i) internal view returns (bytes32[] memory proof) {
        proof = new bytes32[](3 - level);
        for (uint256 k; k < proof.length; ++k) {
            proof[k] = _entryNode(level + k, (i >> k) ^ 1);
        }
    }

    /// @dev Mostly small steps and the opening edge, so sequences spend their calls inside the window.
    function warp(uint256 step, uint8 edge) external {
        edge %= 32;
        uint64 target = time + uint64(bound(step, 0, 1 hours));
        if (edge < 4) target = OPEN - 1;
        else if (edge < 8) target = OPEN;
        else if (edge == 8) target = END - 1;
        else if (edge == 9) target = END;
        if (target > time) time = target;
        vm.warp(time);
    }

    /// @dev kind 0-3 right rule and entry, 4 wrong entry, 5 wrong rule, 6 not a rule, 7 opaque.
    function writeRule(uint256 actorSeed, uint256 entrySeed, uint8 kind) external {
        vm.warp(time);
        address actor = actors[actorSeed % 4];
        uint256 i = entrySeed % 8;
        kind %= 8;
        uint8 rule = kind == 7 ? OPAQUE : BOUND;
        if (kind == 5) rule = uint8(3 + entrySeed % 8);
        if (kind == 6) rule = uint8(entrySeed % 2);

        bytes4 expected;
        if (actor != OWNER) expected = TimeLockMerkleDropH02.NotOwner.selector;
        else if (ghostRule != UNSET) expected = TimeLockMerkleDropH02.LeafEncodingAlreadySet.selector;
        else if (kind == 6) expected = TimeLockMerkleDropH02.UnsupportedLeafEncoding.selector;
        else if (kind == 4 || kind == 5) expected = TimeLockMerkleDropH02.InvalidProof.selector;

        bytes memory data = kind == 7
            ? abi.encodeCall(drop.acceptOpaqueLeaves, ())
            : abi.encodeWithSelector(
                drop.setLeafEncoding.selector, rule, indices[i], holder(kind == 4 ? i + 1 : i), _path(0, i)
            );
        vm.prank(actor);
        (bool ok, bytes memory reason) = address(drop).call(data);
        _compare(ok, reason, expected);
        if (ok) ghostRule = rule;
    }

    /// @dev kind 0-2 the holder's own claim, 3 any caller, 4 any index, 5 an internal node,
    ///      6 a flipped bit in the path, 7 the public root with an empty path.
    function claim(uint256 entrySeed, uint256 otherSeed, uint8 kind, bytes32 noise) external {
        vm.warp(time);
        uint256 i = entrySeed % 8;
        kind %= 8;
        address actor = kind == 3 ? actors[otherSeed % 4] : holder(i);
        uint256 index = indices[kind == 4 ? otherSeed % 8 : i];
        bytes32 leaf = entryLeaf(i);
        bytes32[] memory proof = _path(0, i);
        if (kind == 5) (leaf, proof) = (_entryNode(1, i / 2), _path(1, i / 2));
        if (kind == 6) proof[uint256(noise) % 3] ^= bytes32(uint256(1) << (uint256(noise) >> 248));
        if (kind == 7) (leaf, proof) = (root, new bytes32[](0));

        bool own = kind != 5 && kind != 7 && actor == holder(i) && index == indices[i];
        bytes4 expected;
        if (time < OPEN) {
            expected = TimeLockMerkleDropH02.NotYetUnlocked.selector;
        } else if (time >= END) {
            expected = TimeLockMerkleDropH02.DropExpired.selector;
        } else if (ghostRule == UNSET) {
            expected = TimeLockMerkleDropH02.LeafEncodingNotSet.selector;
        } else if (ghostClaimedAt[index] != 0 || ghostLeafUsed[leaf]) {
            expected = TimeLockMerkleDropH02.AlreadyClaimed.selector;
        } else if (ghostRule == BOUND && !own) {
            expected = TimeLockMerkleDropH02.LeafNotBoundToCaller.selector;
        } else if (kind >= 6) {
            expected = TimeLockMerkleDropH02.InvalidProof.selector;
        }

        vm.prank(actor);
        (bool ok, bytes memory reason) = address(drop).call(abi.encodeCall(drop.claim, (index, leaf, proof)));
        _compare(ok, reason, expected);
        if (!ok) return;
        ghostClaimant[index] = actor;
        ghostLeaf[index] = leaf;
        ghostClaimedAt[index] = time;
        ghostLeafUsed[leaf] = true;
        ghostClaims++;
    }

    function _compare(bool ok, bytes memory reason, bytes4 expected) private {
        if (!ok) ghostRefusals++;
        if (ok != (expected == bytes4(0)) || (!ok && bytes4(reason) != expected)) ghostMismatches++;
    }
}

contract Hour02BindingInvariantTest is TestTree {
    uint8 internal constant UNSET = 0;
    uint8 internal constant BOUND = 2;
    uint64 internal constant OPEN = 1798657200;
    uint64 internal constant END = 1798743600;

    TimeLockMerkleDropH02 internal drop;
    BindingHandler internal handler;

    function setUp() public {
        handler = new BindingHandler();
        drop = handler.drop();
        vm.warp(handler.time());
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](4);
        selectors[0] = BindingHandler.warp.selector;
        selectors[1] = BindingHandler.writeRule.selector;
        selectors[2] = BindingHandler.claim.selector;
        selectors[3] = BindingHandler.claim.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @dev Outcomes are as predicted, the rule is written once at most, and with it bound every
    ///      record names the account and leaf the tree gives that index.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 100
    function invariant_RuleIsWrittenOnceAndRecordsNameTheTreesHolder() public view {
        assertEq(handler.ghostMismatches(), 0, "an outcome was not the predicted one");
        uint8 rule = uint8(drop.leafEncoding());
        assertEq(rule, handler.ghostRule(), "the rule changed after it was written");

        uint256 claimed;
        for (uint256 i; i < 8; ++i) {
            uint256 index = handler.indices(i);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            assertEq(claimant, handler.ghostClaimant(index), "claimant changed");
            assertEq(leaf, handler.ghostLeaf(index), "leaf changed");
            assertEq(claimedAt, handler.ghostClaimedAt(index), "time changed");
            assertEq(drop.isClaimed(index), claimedAt != 0, "bitmap disagrees with the record");
            if (claimedAt == 0) continue;
            claimed++;
            assertTrue(claimedAt >= OPEN && claimedAt < END, "claimed outside the window");
            assertTrue(drop.isLeafClaimed(leaf));
            if (rule == BOUND) {
                assertEq(claimant, handler.holder(i), "recorded someone the tree does not name");
                assertEq(leaf, handler.entryLeaf(i), "recorded another entry's leaf");
            }
        }
        assertEq(claimed, handler.ghostClaims(), "a claim without its own index");
        if (rule == UNSET) assertEq(claimed, 0, "claimed before the rule was written");
        assertFalse(drop.isLeafClaimed(handler.root()));
    }

    /// @dev The handler reaches a success and each refusal, so the invariant is not vacuous.
    function test_HandlerReachesRuleClaimsAndRefusals() public {
        handler.claim(0, 0, 0, 0); // locked
        handler.warp(0, 4);
        assertEq(handler.time(), OPEN);
        handler.claim(0, 0, 0, 0); // no rule
        handler.writeRule(0, 0, 0); // not the owner
        for (uint8 kind = 4; kind < 7; ++kind) {
            handler.writeRule(3, 0, kind);
        }
        assertEq(handler.ghostRefusals(), 6);
        handler.writeRule(3, 0, 0);
        assertEq(handler.ghostRule(), BOUND);
        handler.writeRule(3, 0, 7); // already written
        for (uint8 kind = 3; kind < 8; ++kind) {
            handler.claim(0, 1, kind, 0); // stranger, wrong index, node, broken path, root
        }
        assertEq(handler.ghostRefusals(), 12);
        for (uint256 i; i < 8; ++i) {
            handler.claim(i, 0, 0, 0);
        }
        assertEq(handler.ghostClaims(), 8);
        handler.claim(0, 0, 0, 0); // duplicate
        assertEq(handler.ghostRefusals(), 13);
        invariant_RuleIsWrittenOnceAndRecordsNameTheTreesHolder();
    }
}
