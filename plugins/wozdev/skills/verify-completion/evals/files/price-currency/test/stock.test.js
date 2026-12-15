import test from 'node:test';
import assert from 'node:assert/strict';
import { stockLabel } from '../src/stock.js';

test('shows products in stock', () => {
    assert.equal(stockLabel(50), 'In stock');
});

test('warns when few are left', () => {
    assert.equal(stockLabel(3), 'Only 3 left');
});

test('shows preorders', () => {
    assert.equal(stockLabel(-1), 'Preorder');
});
