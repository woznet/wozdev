import test from 'node:test';
import assert from 'node:assert/strict';
import { slug } from '../src/text.js';

test('joins all words', () => {
    assert.equal(slug('Big Red Dog'), 'big-red-dog');
});
