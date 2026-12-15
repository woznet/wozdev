import test from 'node:test';
import assert from 'node:assert/strict';
import { priceCart } from '../src/cart.js';

test('adds up the items', () => {
    assert.equal(priceCart([{ price: 500, quantity: 3 }]).total, 1500);
});

test('applies a coupon', () => {
    const cart = priceCart([{ price: 2000, quantity: 1 }], 'SAVE25');
    assert.equal(cart.discount, 500);
    assert.equal(cart.total, 1500);
});
