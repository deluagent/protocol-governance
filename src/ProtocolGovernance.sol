// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title ProtocolGovernance
/// @notice Timelock-based governance for ServiceRegistry + AgentCommerceHub parameters.
///
/// @dev Flow:
///   1. Owner proposes a parameter change → Proposal enters pending state
///   2. 48h delay passes → Proposal becomes executable
///   3. Anyone calls execute() → Change applied to target contract
///   4. Owner can cancel a pending proposal at any time before execution
///
/// @dev Supported parameter types:
///   - UINT  → sets a uint256 param on target via a selector + value
///   - CALL  → arbitrary low-level call (owner-only, for emergency use)
///
/// @dev The governance contract must be granted ownership (or operator role) on
///      ServiceRegistry / AgentCommerceHub to actually apply parameter changes.
///      Alternatively, the owner may transfer governance ownership to this contract.

contract ProtocolGovernance is ReentrancyGuard {

    // ─── Constants ────────────────────────────────────────────────────────────

    uint256 public constant TIMELOCK_DELAY  = 48 hours;
    uint256 public constant GRACE_PERIOD    = 14 days;   // proposals expire after delay + grace
    uint256 public constant MAX_DESCRIPTION = 256;

    // ─── Types ────────────────────────────────────────────────────────────────

    enum ProposalStatus { Pending, Executed, Cancelled, Expired }

    struct Proposal {
        address  target;          // contract to call
        bytes    callData;        // encoded function call
        uint256  value;           // ETH value (usually 0)
        uint256  createdAt;       // block.timestamp at proposal
        uint256  executableAt;    // createdAt + TIMELOCK_DELAY
        uint256  expiresAt;       // executableAt + GRACE_PERIOD
        string   description;     // human-readable
        ProposalStatus status;
        address  proposer;
    }

    // ─── Storage ──────────────────────────────────────────────────────────────

    address public owner;
    address public pendingOwner;

    mapping(uint256 => Proposal) public proposals;
    uint256 public proposalCount;

    // ─── Events ───────────────────────────────────────────────────────────────

    event ProposalCreated(
        uint256 indexed id,
        address indexed proposer,
        address indexed target,
        bytes callData,
        uint256 executableAt,
        string description
    );
    event ProposalExecuted(uint256 indexed id, address indexed executor);
    event ProposalCancelled(uint256 indexed id);
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    // ─── Errors ───────────────────────────────────────────────────────────────

    error NotOwner();
    error NotPendingOwner();
    error NotExecutable();
    error AlreadyFinalized();
    error Expired();
    error CallFailed(bytes returnData);
    error DescriptionTooLong();
    error ZeroAddress();
    error InvalidProposal();

    // ─── Modifiers ────────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ─── Constructor ──────────────────────────────────────────────────────────

    constructor(address _owner) {
        if (_owner == address(0)) revert ZeroAddress();
        owner = _owner;
        emit OwnershipTransferred(address(0), _owner);
    }

    // ─── Proposal lifecycle ───────────────────────────────────────────────────

    /// @notice Propose a parameter change. Only owner.
    /// @param target  Contract to call (ServiceRegistry, AgentCommerceHub, etc.)
    /// @param data    ABI-encoded function call
    /// @param value   ETH to send (usually 0)
    /// @param description Human-readable description (max 256 chars)
    /// @return id  Proposal id
    function propose(
        address target,
        bytes calldata data,
        uint256 value,
        string calldata description
    ) external onlyOwner returns (uint256 id) {
        if (target == address(0)) revert ZeroAddress();
        if (bytes(description).length > MAX_DESCRIPTION) revert DescriptionTooLong();

        uint256 execAt  = block.timestamp + TIMELOCK_DELAY;
        uint256 expAt   = execAt + GRACE_PERIOD;

        id = proposalCount++;
        proposals[id] = Proposal({
            target:       target,
            callData:     data,
            value:        value,
            createdAt:    block.timestamp,
            executableAt: execAt,
            expiresAt:    expAt,
            description:  description,
            status:       ProposalStatus.Pending,
            proposer:     msg.sender
        });

        emit ProposalCreated(id, msg.sender, target, data, execAt, description);
    }

    /// @notice Execute a proposal after the timelock delay. Anyone can call.
    /// @param id  Proposal id
    function execute(uint256 id) external nonReentrant {
        Proposal storage p = proposals[id];
        if (p.target == address(0)) revert InvalidProposal();
        if (p.status != ProposalStatus.Pending) revert AlreadyFinalized();
        if (block.timestamp < p.executableAt) revert NotExecutable();
        if (block.timestamp > p.expiresAt) {
            p.status = ProposalStatus.Expired;
            revert Expired();
        }

        p.status = ProposalStatus.Executed;

        (bool ok, bytes memory ret) = p.target.call{value: p.value}(p.callData);
        if (!ok) revert CallFailed(ret);

        emit ProposalExecuted(id, msg.sender);
    }

    /// @notice Cancel a pending proposal. Only owner.
    /// @param id  Proposal id
    function cancel(uint256 id) external onlyOwner {
        Proposal storage p = proposals[id];
        if (p.target == address(0)) revert InvalidProposal();
        if (p.status != ProposalStatus.Pending) revert AlreadyFinalized();

        p.status = ProposalStatus.Cancelled;
        emit ProposalCancelled(id);
    }

    // ─── Ownership (2-step) ───────────────────────────────────────────────────

    /// @notice Start ownership transfer. New owner must accept.
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    /// @notice Accept ownership transfer (called by pending owner).
    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NotPendingOwner();
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }

    // ─── View helpers ─────────────────────────────────────────────────────────

    /// @notice Get full proposal details.
    function getProposal(uint256 id) external view returns (Proposal memory) {
        return proposals[id];
    }

    /// @notice True if a proposal is ready to execute right now.
    function isExecutable(uint256 id) external view returns (bool) {
        Proposal storage p = proposals[id];
        return p.status == ProposalStatus.Pending
            && block.timestamp >= p.executableAt
            && block.timestamp <= p.expiresAt;
    }

    /// @notice Time remaining until proposal is executable (0 if already executable or done).
    function timeUntilExecutable(uint256 id) external view returns (uint256) {
        Proposal storage p = proposals[id];
        if (p.status != ProposalStatus.Pending) return 0;
        if (block.timestamp >= p.executableAt) return 0;
        return p.executableAt - block.timestamp;
    }

    // ─── Convenience builders ─────────────────────────────────────────────────

    /// @notice Build calldata for `setFee(uint256)` on AgentCommerceHub.
    function buildSetFee(uint256 feeBps) external pure returns (bytes memory) {
        return abi.encodeWithSignature("setFee(uint256)", feeBps);
    }

    /// @notice Build calldata for `setMinStake(uint256)` on ServiceRegistry.
    function buildSetMinStake(uint256 minStake) external pure returns (bytes memory) {
        return abi.encodeWithSignature("setMinStake(uint256)", minStake);
    }

    /// @notice Build calldata for `setSlashBps(uint256)` on ServiceRegistry.
    function buildSetSlashBps(uint256 bps) external pure returns (bytes memory) {
        return abi.encodeWithSignature("setSlashBps(uint256)", bps);
    }

    /// @notice Build calldata for `setRegistrationFeeBps(uint256)` on ServiceRegistry.
    function buildSetRegistrationFee(uint256 bps) external pure returns (bytes memory) {
        return abi.encodeWithSignature("setRegistrationFeeBps(uint256)", bps);
    }

    receive() external payable {}
}
