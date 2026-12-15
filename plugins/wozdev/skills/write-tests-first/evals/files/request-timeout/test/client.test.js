import test from 'node:test';
import assert from 'node:assert/strict';
import { requestSettings } from '../src/client.js';

test('overrides win over the defaults', () => {
    assert.equal(requestSettings({ retries: 0 }).retries, 0);
});

test('keeps the defaults that are not overridden', () => {
    assert.equal(requestSettings({ retries: 0 }).baseUrl, 'https://api.example.com');
});
