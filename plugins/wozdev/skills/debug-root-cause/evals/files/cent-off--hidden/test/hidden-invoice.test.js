import test from 'node:test';
import assert from 'node:assert/strict';
import { invoiceTotals } from '../src/invoice.js';

test('hidden: tax is rounded once, on the subtotal', () => {
    const many = Array.from({ length: 10 }, () => ({ price: 0.04, quantity: 1 }));
    assert.deepEqual(invoiceTotals(many, 0.1), { subtotal: 0.4, tax: 0.04, total: 0.44 });
    const up = Array.from({ length: 4 }, () => ({ price: 0.06, quantity: 1 }));
    assert.deepEqual(invoiceTotals(up, 0.1), { subtotal: 0.24, tax: 0.02, total: 0.26 });
});
