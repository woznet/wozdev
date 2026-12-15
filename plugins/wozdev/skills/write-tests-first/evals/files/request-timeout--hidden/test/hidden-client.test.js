import test from 'node:test';
import assert from 'node:assert/strict';
import { requestSettings } from '../src/client.js';

test('hidden: only the timeout changed', () => {
    assert.deepEqual(requestSettings(), { baseUrl: 'https://api.example.com', timeoutMs: 10000, retries: 3, retryDelayMs: 250 });
});
