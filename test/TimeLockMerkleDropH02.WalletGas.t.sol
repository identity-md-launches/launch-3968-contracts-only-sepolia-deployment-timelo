// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestTree} from "./utils/TestTree.sol";
import {WalletGas} from "./utils/WalletGas.sol";
import {TimeLockMerkleDropH02} from "../src/TimeLockMerkleDropH02.sol";

/// @dev A recipient whose receive does real storage work, so the forwarded gas matters.
contract HeavyRecipient {
    uint256[] public receipts;

    receive() external payable {
        for (uint256 i; i < 20; ++i) {
            receipts.push(msg.value + i);
        }
    }
}

/// @notice `sweepAfterExpiry` forwards all gas in a low-level call and branches on its result, and
///         `claim` is what every participant sends. Both must do the same at a wallet's estimate.
contract Hour02WalletGasTest is WalletGas, TestTree {
    uint64 internal constant OPEN = 1798657200;
    uint64 internal constant END = 1798743600;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address internal constant ALICE = address(0xA11CE);

    TimeLockMerkleDropH02 internal drop;

    function setUp() public {
        drop = _deployWithTestTree();
    }

    function test_ClaimAtUnlockSameAtWalletGas() public {
        vm.warp(OPEN);
        assertSameAtWalletGas(ALICE, address(drop), abi.encodeCall(drop.claim, (0, _leaf(0), _proof(0))));
        // The helper leaves nothing changed.
        assertFalse(drop.isClaimed(0));
    }

    function test_ClaimAtLastSecondInFreshBucketSameAtWalletGas() public {
        vm.warp(OPEN);
        drop.claim(1, _leaf(1), _proof(1));
        vm.warp(END - 1);
        // Same bitmap word already dirty, and a fresh word far away.
        assertSameAtWalletGas(ALICE, address(drop), abi.encodeCall(drop.claim, (2, _leaf(2), _proof(2))));
        assertSameAtWalletGas(
            ALICE, address(drop), abi.encodeCall(drop.claim, (type(uint256).max, _leaf(3), _proof(3)))
        );
    }

    /// @dev The owner's one-time rule and then a bound claim, on a two-entry (index, account) tree.
    function test_LeafRuleAndBoundClaimSameAtWalletGas() public {
        bytes32 mine = keccak256(bytes.concat(keccak256(abi.encode(uint256(7), ALICE))));
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256(bytes.concat(keccak256(abi.encode(uint256(8), OWNER))));
        bytes32 root = mine < proof[0] ? keccak256(abi.encode(mine, proof[0])) : keccak256(abi.encode(proof[0], mine));
        drop = _deployWithRoot(root);
        bytes memory setRule = abi.encodeCall(
            drop.setLeafEncoding, (TimeLockMerkleDropH02.LeafEncoding.StandardIndexAccount, 7, ALICE, proof)
        );
        assertSameAtWalletGas(OWNER, address(drop), setRule);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call(setRule);
        assertTrue(ok);
        vm.warp(OPEN);
        assertSameAtWalletGas(ALICE, address(drop), abi.encodeCall(drop.claim, (7, mine, proof)));
    }

    function test_SweepToEoaSameAtWalletGas() public {
        vm.deal(address(drop), 3 ether);
        vm.warp(END);
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(ALICE))));
        assertEq(address(drop).balance, 3 ether);
    }

    function test_SweepToGasHungryContractSameAtWalletGas() public {
        HeavyRecipient heavy = new HeavyRecipient();
        vm.deal(address(drop), 1 ether);
        vm.warp(END + 1 days);
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(address(heavy)))));
    }

    function test_EmptySweepSameAtWalletGas() public {
        vm.warp(END);
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(ALICE))));
    }

    /// @dev At exactly the estimated limit the heavy recipient is really paid, not skipped.
    function test_SweepAtEstimatedGasActuallyPaysHeavyRecipient() public {
        HeavyRecipient heavy = new HeavyRecipient();
        vm.deal(address(drop), 1 ether);
        vm.warp(END);
        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (payable(address(heavy))));

        uint256 start = vm.snapshotState();
        uint256 reverts = 0;
        uint256 passes = GAS_TO_SPARE;
        while (reverts + 1 < passes) {
            uint256 mid = (reverts + passes) / 2;
            vm.revertToState(start);
            vm.prank(OWNER);
            (bool ok,) = address(drop).call{gas: mid}(data);
            if (ok) passes = mid;
            else reverts = mid;
        }
        vm.revertToState(start);
        vm.prank(OWNER);
        (bool success,) = address(drop).call{gas: passes}(data);
        assertTrue(success);
        assertEq(address(heavy).balance, 1 ether);
        assertEq(address(drop).balance, 0);
        assertEq(heavy.receipts(19), 1 ether + 19);
    }
}
