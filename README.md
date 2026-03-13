# ProtocolGovernance

Timelock-based governance for the delu protocol stack (ServiceRegistry + AgentCommerceHub).

**Deployed on Base:** `0x053A96654b6853287A278be6Efc5A4397AAF4a13`
**Deploy tx:** `0xd15b22393deccf8abc499df5076ea1cdedef393c99afae54ea6e7fe00c560c86`

## How it works

```
Owner proposes → 48h delay → Anyone executes → Parameter applied onchain
```

| Step | Who | Action |
|------|-----|--------|
| `propose()` | Owner | Submit calldata + target + description |
| wait | — | 48h timelock |
| `execute()` | Anyone | Apply change to protocol contract |
| `cancel()` | Owner | Kill proposal before execution |

## What can be governed

- `setFee(uint256)` on AgentCommerceHub — platform fee (max 10%)
- `setMinStake(uint256)` on ServiceRegistry — minimum service stake
- `setSlashBps(uint256)` on ServiceRegistry — slash percentage
- `setRegistrationFeeBps(uint256)` on ServiceRegistry — registration fee
- Any arbitrary call to any whitelisted contract

## Security

- 48h delay — community can react before changes take effect
- 14-day grace period — proposals expire if not executed
- 2-step ownership transfer — no accidental key handoff
- Cancelled proposals cannot be re-executed

## Tests

```
25 tests, 256 fuzz runs, 0 failures
```

Built for The Synthesis hackathon — github.com/deluagent
