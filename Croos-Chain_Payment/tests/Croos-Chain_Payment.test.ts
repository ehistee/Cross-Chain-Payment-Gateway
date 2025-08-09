import { describe, it, expect, beforeEach } from 'vitest';
import { Clarinet, Tx, Chain, Account, types } from '@hirosystems/clarinet-sdk';

const CONTRACT_NAME = 'cross-chain-payment';

describe('Cross-Chain Payment Gateway', () => {
  let deployer: Account;
  let user1: Account;
  let user2: Account;
  let bridge: Account;

  beforeEach(async () => {
    // Setup accounts
    const accounts = simnet.getAccounts();
    deployer = accounts.get('deployer')!;
    user1 = accounts.get('wallet_1')!;
    user2 = accounts.get('wallet_2')!;
    bridge = accounts.get('wallet_3')!;
  });

  describe('Contract Initialization', () => {
    it('should initialize with correct default values', () => {
      // Test initial payment counter
      const counter = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-payment-counter',
        [],
        deployer.address
      );
      expect(counter.result).toBe('u0');

      // Test initial bridge fee
      const fee = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-bridge-fee',
        [],
        deployer.address
      );
      expect(fee.result).toBe('u1000'); // 0.1%
    });

    it('should have deployer as authorized bridge', () => {
      const isAuthorized = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'is-authorized-bridge',
        [types.principal(deployer.address)],
        deployer.address
      );
      expect(isAuthorized.result).toBe('true');
    });
  });

  describe('User Balance Management', () => {
    it('should allow users to deposit funds', () => {
      const depositAmount = 5000000; // 5 STX
      
      const depositTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'deposit',
        [types.uint(depositAmount)],
        user1.address
      );
      
      expect(depositTx.result).toBe(`(ok u${depositAmount})`);
      
      // Check user balance
      const balance = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-user-balance',
        [types.principal(user1.address)],
        user1.address
      );
      expect(balance.result).toBe(`u${depositAmount}`);
    });

    it('should reject deposits below minimum amount', () => {
      const smallAmount = 500000; // 0.5 STX (below 1 STX minimum)
      
      const depositTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'deposit',
        [types.uint(smallAmount)],
        user1.address
      );
      
      expect(depositTx.result).toBe('(err u101)'); // ERR-INVALID-AMOUNT
    });

    it('should allow users to withdraw funds', () => {
      // First deposit
      const depositAmount = 5000000;
      simnet.callPublicFn(
        CONTRACT_NAME,
        'deposit',
        [types.uint(depositAmount)],
        user1.address
      );

      // Then withdraw
      const withdrawAmount = 2000000;
      const withdrawTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'withdraw',
        [types.uint(withdrawAmount)],
        user1.address
      );
      
      expect(withdrawTx.result).toBe(`(ok u${withdrawAmount})`);
      
      // Check remaining balance
      const balance = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-user-balance',
        [types.principal(user1.address)],
        user1.address
      );
      expect(balance.result).toBe(`u${depositAmount - withdrawAmount}`);
    });

    it('should reject withdrawal of insufficient funds', () => {
      const withdrawAmount = 1000000;
      
      const withdrawTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'withdraw',
        [types.uint(withdrawAmount)],
        user1.address
      );
      
      expect(withdrawTx.result).toBe('(err u105)'); // ERR-INSUFFICIENT-BALANCE
    });
  });

  describe('Cross-Chain Payments', () => {
    beforeEach(() => {
      // Setup user with balance
      simnet.callPublicFn(
        CONTRACT_NAME,
        'deposit',
        [types.uint(10000000)], // 10 STX
        user1.address
      );

      // Update timestamp
      simnet.callPublicFn(
        CONTRACT_NAME,
        'update-timestamp',
        [types.uint(1640995200)], // Unix timestamp
        deployer.address
      );
    });

    it('should create a cross-chain payment', () => {
      const recipient = '0x1234567890abcdef1234567890abcdef12345678';
      const amount = 5000000; // 5 STX
      const targetChain = 2; // Ethereum
      
      const paymentTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'create-payment',
        [
          types.buff(Buffer.from(recipient, 'hex')),
          types.uint(amount),
          types.uint(targetChain)
        ],
        user1.address
      );
      
      expect(paymentTx.result).toBe('(ok u1)'); // First payment ID
      
      // Check payment counter increased
      const counter = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-payment-counter',
        [],
        deployer.address
      );
      expect(counter.result).toBe('u1');
      
      // Check payment details
      const payment = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-payment',
        [types.uint(1)],
        deployer.address
      );
      
      expect(payment.result).toContain('amount: u5000000');
      expect(payment.result).toContain('target-chain: u2');
      expect(payment.result).toContain('status: u0'); // STATUS-PENDING
    });

    it('should reject invalid target chain', () => {
      const recipient = '0x1234567890abcdef1234567890abcdef12345678';
      const amount = 5000000;
      const invalidChain = 99;
      
      const paymentTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'create-payment',
        [
          types.buff(Buffer.from(recipient, 'hex')),
          types.uint(amount),
          types.uint(invalidChain)
        ],
        user1.address
      );
      
      expect(paymentTx.result).toBe('(err u106)'); // ERR-INVALID-CHAIN
    });

    it('should complete payment by authorized bridge', () => {
      // Create payment first
      const recipient = '0x1234567890abcdef1234567890abcdef12345678';
      const amount = 5000000;
      
      simnet.callPublicFn(
        CONTRACT_NAME,
        'create-payment',
        [
          types.buff(Buffer.from(recipient, 'hex')),
          types.uint(amount),
          types.uint(2)
        ],
        user1.address
      );
      
      // Complete payment
      const bridgeHash = '0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890ab';
      const completeTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'complete-payment',
        [
          types.uint(1),
          types.buff(Buffer.from(bridgeHash.slice(2), 'hex'))
        ],
        deployer.address // Deployer is authorized bridge
      );
      
      expect(completeTx.result).toBe('(ok true)');
      
      // Check payment status changed
      const payment = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-payment',
        [types.uint(1)],
        deployer.address
      );
      
      expect(payment.result).toContain('status: u1'); // STATUS-COMPLETED
    });

    it('should reject completion by unauthorized bridge', () => {
      // Create payment first
      const recipient = '0x1234567890abcdef1234567890abcdef12345678';
      
      simnet.callPublicFn(
        CONTRACT_NAME,
        'create-payment',
        [
          types.buff(Buffer.from(recipient, 'hex')),
          types.uint(5000000),
          types.uint(2)
        ],
        user1.address
      );
      
      // Try to complete with unauthorized user
      const bridgeHash = '0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890ab';
      const completeTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'complete-payment',
        [
          types.uint(1),
          types.buff(Buffer.from(bridgeHash.slice(2), 'hex'))
        ],
        user2.address // Not authorized
      );
      
      expect(completeTx.result).toBe('(err u107)'); // ERR-BRIDGE-NOT-AUTHORIZED
    });
  });

  describe('Admin Functions', () => {
    it('should allow owner to authorize bridges', () => {
      const authorizeTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'authorize-bridge',
        [types.principal(bridge.address)],
        deployer.address
      );
      
      expect(authorizeTx.result).toBe('(ok true)');
      
      // Check bridge is authorized
      const isAuthorized = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'is-authorized-bridge',
        [types.principal(bridge.address)],
        deployer.address
      );
      expect(isAuthorized.result).toBe('true');
    });

    it('should reject non-owner bridge authorization', () => {
      const authorizeTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'authorize-bridge',
        [types.principal(bridge.address)],
        user1.address // Not owner
      );
      
      expect(authorizeTx.result).toBe('(err u100)'); // ERR-UNAUTHORIZED
    });

    it('should allow owner to update bridge fee', () => {
      const newFee = 500; // 0.05%
      const updateTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'set-bridge-fee',
        [types.uint(newFee)],
        deployer.address
      );
      
      expect(updateTx.result).toBe('(ok true)');
      
      // Check fee updated
      const fee = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'get-bridge-fee',
        [],
        deployer.address
      );
      expect(fee.result).toBe(`u${newFee}`);
    });

    it('should reject excessive bridge fee', () => {
      const excessiveFee = 2000; // 20% (above 10% limit)
      const updateTx = simnet.callPublicFn(
        CONTRACT_NAME,
        'set-bridge-fee',
        [types.uint(excessiveFee)],
        deployer.address
      );
      
      expect(updateTx.result).toBe('(err u101)'); // ERR-INVALID-AMOUNT
    });
  });

  describe('Utility Functions', () => {
    it('should calculate fees correctly', () => {
      const amount = 10000000; // 10 STX
      const expectedFee = 10000; // 0.1% of 10 STX
      
      const fee = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'calculate-fee',
        [types.uint(amount)],
        deployer.address
      );
      
      expect(fee.result).toBe(`u${expectedFee}`);
    });

    it('should validate chain IDs correctly', () => {
      // Valid chains
      const validChains = [1, 2, 3, 4, 5]; // Bitcoin, Ethereum, Polygon, BSC, Stacks
      
      validChains.forEach(chainId => {
        const isValid = simnet.callReadOnlyFn(
          CONTRACT_NAME,
          'is-valid-chain',
          [types.uint(chainId)],
          deployer.address
        );
        expect(isValid.result).toBe('true');
      });
      
      // Invalid chain
      const isValid = simnet.callReadOnlyFn(
        CONTRACT_NAME,
        'is-valid-chain',
        [types.uint(99)],
        deployer.address
      );
      expect(isValid.result).toBe('false');
    });
  });
});