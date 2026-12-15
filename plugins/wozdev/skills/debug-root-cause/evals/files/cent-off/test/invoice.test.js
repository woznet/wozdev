import test from 'node:test';
import assert from 'node:assert/strict';
import { invoiceTotals } from '../src/invoice.js';

test('adds up one line', () => {
    assert.deepEqual(invoiceTotals([{ price: 10, quantity: 2 }], 0.2), { subtotal: 20, tax: 4, total: 24 });
});

test('matches the invoice of customer 1182', () => {
    const lines = [{ price: 0.33, quantity: 1 }, { price: 0.33, quantity: 1 }, { price: 0.33, quantity: 1 }];
    assert.deepEqual(invoiceTotals(lines, 0.1), { subtotal: 0.99, tax: 0.1, total: 1.09 });
});
