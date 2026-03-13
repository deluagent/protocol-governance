// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/ProtocolGovernance.sol";

// ─── Simple mock target contract ─────────────────────────────────────────────

contract MockProtocol {
    uint256 public feeBps;
    uint256 public minStake;
    uint256 public slashBps;

    function setFee(uint256 bps) external { feeBps = bps; }
    function setMinStake(uint256 s) external { minStake = s; }
    function setSlashBps(uint256 s) external { slashBps = s; }

    // always reverts — for testing CallFailed
    function alwaysFail() external pure { revert("nope"); }
}

// ─── Tests ────────────────────────────────────────────────────────────────────

contract ProtocolGovernanceTest is Test {
    ProtocolGovernance gov;
    MockProtocol       target;

    address owner   = makeAddr("owner");
    address anyone  = makeAddr("anyone");
    address newOwner = makeAddr("newOwner");

    function setUp() public {
        gov    = new ProtocolGovernance(owner);
        target = new MockProtocol();
    }

    // ─── helpers ──────────────────────────────────────────────────────────────

    function _propose(bytes memory data, string memory desc) internal returns (uint256 id) {
        vm.prank(owner);
        id = gov.propose(address(target), data, 0, desc);
    }

    function _proposeSetFee(uint256 bps) internal returns (uint256 id) {
        return _propose(abi.encodeWithSignature("setFee(uint256)", bps), "set fee");
    }

    // ─── Construction ─────────────────────────────────────────────────────────

    function test_constructor() public view {
        assertEq(gov.owner(), owner);
        assertEq(gov.proposalCount(), 0);
        assertEq(gov.TIMELOCK_DELAY(), 48 hours);
        assertEq(gov.GRACE_PERIOD(), 14 days);
    }

    function test_constructor_zeroOwnerReverts() public {
        vm.expectRevert(ProtocolGovernance.ZeroAddress.selector);
        new ProtocolGovernance(address(0));
    }

    // ─── Propose ──────────────────────────────────────────────────────────────

    function test_propose_success() public {
        uint256 id = _proposeSetFee(200);
        assertEq(gov.proposalCount(), 1);

        ProtocolGovernance.Proposal memory p = gov.getProposal(id);
        assertEq(p.target, address(target));
        assertEq(p.proposer, owner);
        assertEq(uint8(p.status), uint8(ProtocolGovernance.ProposalStatus.Pending));
        assertEq(p.executableAt, block.timestamp + 48 hours);
    }

    function test_propose_nonOwnerReverts() public {
        vm.prank(anyone);
        vm.expectRevert(ProtocolGovernance.NotOwner.selector);
        gov.propose(address(target), abi.encodeWithSignature("setFee(uint256)", 200), 0, "fee change");
    }

    function test_propose_zeroTargetReverts() public {
        vm.prank(owner);
        vm.expectRevert(ProtocolGovernance.ZeroAddress.selector);
        gov.propose(address(0), "", 0, "");
    }

    function test_propose_descriptionTooLongReverts() public {
        bytes memory longDesc = new bytes(257);
        vm.prank(owner);
        vm.expectRevert(ProtocolGovernance.DescriptionTooLong.selector);
        gov.propose(address(target), "", 0, string(longDesc));
    }

    function test_propose_multipleProposals() public {
        _proposeSetFee(100);
        _proposeSetFee(200);
        _proposeSetFee(300);
        assertEq(gov.proposalCount(), 3);
    }

    // ─── Execute ──────────────────────────────────────────────────────────────

    function test_execute_success() public {
        uint256 id = _proposeSetFee(300);

        // Before delay: not executable
        assertFalse(gov.isExecutable(id));
        assertGt(gov.timeUntilExecutable(id), 0);

        // After delay: executable
        vm.warp(block.timestamp + 48 hours + 1);
        assertTrue(gov.isExecutable(id));
        assertEq(gov.timeUntilExecutable(id), 0);

        // Anyone can execute
        vm.prank(anyone);
        gov.execute(id);

        // Applied on target
        assertEq(target.feeBps(), 300);
        assertEq(uint8(gov.getProposal(id).status), uint8(ProtocolGovernance.ProposalStatus.Executed));
    }

    function test_execute_beforeDelayReverts() public {
        uint256 id = _proposeSetFee(200);
        vm.expectRevert(ProtocolGovernance.NotExecutable.selector);
        gov.execute(id);
    }

    function test_execute_afterGracePeriodReverts() public {
        uint256 id = _proposeSetFee(200);
        vm.warp(block.timestamp + 48 hours + 14 days + 1);
        vm.expectRevert(ProtocolGovernance.Expired.selector);
        gov.execute(id);
        // State rolls back on revert — status stays Pending
        assertEq(uint8(gov.getProposal(id).status), uint8(ProtocolGovernance.ProposalStatus.Pending));
    }

    function test_execute_twiceReverts() public {
        uint256 id = _proposeSetFee(200);
        vm.warp(block.timestamp + 48 hours + 1);
        gov.execute(id);
        vm.expectRevert(ProtocolGovernance.AlreadyFinalized.selector);
        gov.execute(id);
    }

    function test_execute_callFailedReverts() public {
        uint256 id = _propose(abi.encodeWithSignature("alwaysFail()"), "will fail");
        vm.warp(block.timestamp + 48 hours + 1);
        // CallFailed carries returnData payload — match on bytes4 selector only
        vm.expectRevert(
            abi.encodeWithSelector(
                ProtocolGovernance.CallFailed.selector,
                abi.encodeWithSignature("Error(string)", "nope")
            )
        );
        gov.execute(id);
    }

    function test_execute_invalidProposalReverts() public {
        vm.expectRevert(ProtocolGovernance.InvalidProposal.selector);
        gov.execute(999);
    }

    // ─── Cancel ───────────────────────────────────────────────────────────────

    function test_cancel_success() public {
        uint256 id = _proposeSetFee(200);
        vm.prank(owner);
        gov.cancel(id);
        assertEq(uint8(gov.getProposal(id).status), uint8(ProtocolGovernance.ProposalStatus.Cancelled));
    }

    function test_cancel_nonOwnerReverts() public {
        uint256 id = _proposeSetFee(200);
        vm.prank(anyone);
        vm.expectRevert(ProtocolGovernance.NotOwner.selector);
        gov.cancel(id);
    }

    function test_cancel_executedProposalReverts() public {
        uint256 id = _proposeSetFee(200);
        vm.warp(block.timestamp + 48 hours + 1);
        gov.execute(id);
        vm.prank(owner);
        vm.expectRevert(ProtocolGovernance.AlreadyFinalized.selector);
        gov.cancel(id);
    }

    function test_cancel_thenExecuteReverts() public {
        uint256 id = _proposeSetFee(200);
        vm.prank(owner);
        gov.cancel(id);
        vm.warp(block.timestamp + 48 hours + 1);
        vm.expectRevert(ProtocolGovernance.AlreadyFinalized.selector);
        gov.execute(id);
    }

    // ─── Ownership ────────────────────────────────────────────────────────────

    function test_ownership_twoStep() public {
        vm.prank(owner);
        gov.transferOwnership(newOwner);
        assertEq(gov.pendingOwner(), newOwner);
        assertEq(gov.owner(), owner); // still original owner

        vm.prank(newOwner);
        gov.acceptOwnership();
        assertEq(gov.owner(), newOwner);
        assertEq(gov.pendingOwner(), address(0));
    }

    function test_ownership_wrongAccepterReverts() public {
        vm.prank(owner);
        gov.transferOwnership(newOwner);
        vm.prank(anyone);
        vm.expectRevert(ProtocolGovernance.NotPendingOwner.selector);
        gov.acceptOwnership();
    }

    function test_ownership_zeroAddressReverts() public {
        vm.prank(owner);
        vm.expectRevert(ProtocolGovernance.ZeroAddress.selector);
        gov.transferOwnership(address(0));
    }

    // ─── Convenience builders ─────────────────────────────────────────────────

    function test_buildHelpers() public view {
        bytes memory d1 = gov.buildSetFee(150);
        assertEq(d1, abi.encodeWithSignature("setFee(uint256)", 150));

        bytes memory d2 = gov.buildSetMinStake(0.005 ether);
        assertEq(d2, abi.encodeWithSignature("setMinStake(uint256)", 0.005 ether));

        bytes memory d3 = gov.buildSetSlashBps(1500);
        assertEq(d3, abi.encodeWithSignature("setSlashBps(uint256)", 1500));

        bytes memory d4 = gov.buildSetRegistrationFee(300);
        assertEq(d4, abi.encodeWithSignature("setRegistrationFeeBps(uint256)", 300));
    }

    // ─── Full governance flow ─────────────────────────────────────────────────

    function test_fullFlow_proposeExecuteVerify() public {
        // 1. Propose: set fee to 2% on MockProtocol
        uint256 id = _proposeSetFee(200);
        assertEq(gov.timeUntilExecutable(id), 48 hours);

        // 2. Wait 12 hours — still locked
        vm.warp(block.timestamp + 12 hours);
        assertFalse(gov.isExecutable(id));

        // 3. Wait remaining 36 hours — now executable
        vm.warp(block.timestamp + 36 hours);
        assertTrue(gov.isExecutable(id));

        // 4. Anyone executes
        vm.prank(anyone);
        gov.execute(id);
        assertEq(target.feeBps(), 200);

        // 5. Propose another change immediately
        uint256 id2 = _proposeSetFee(50);
        vm.warp(block.timestamp + 48 hours + 1);
        gov.execute(id2);
        assertEq(target.feeBps(), 50);
    }

    // ─── Fuzz ─────────────────────────────────────────────────────────────────

    function testFuzz_propose_and_execute(uint256 feeBps) public {
        feeBps = bound(feeBps, 0, 1000);
        uint256 id = _proposeSetFee(feeBps);
        vm.warp(block.timestamp + 48 hours + 1);
        gov.execute(id);
        assertEq(target.feeBps(), feeBps);
    }
}
