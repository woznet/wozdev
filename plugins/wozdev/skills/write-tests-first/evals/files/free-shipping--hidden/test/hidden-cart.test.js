import test from 'node:test';
import assert from 'node:assert/strict';
import { priceCart } from '../src/cart.js';

const shipping = (price, coupon) => priceCart([{ price, quantity: 1 }], coupon).shipping;

test('hidden: free from 100.00 after the coupon', () => {
    assert.equal(shipping(9999), 800);
    assert.equal(shipping(10000), 0);
    assert.equal(shipping(12000, 'SAVE25'), 800);
    assert.equal(shipping(20000, 'SAVE25'), 0);
});

test('hidden: the total leaves shipping out', () => {
    assert.deepEqual(priceCart([{ price: 2000, quantity: 1 }], 'SAVE10'), { subtotal: 2000, discount: 200, total: 1800, shipping: 800 });
});
