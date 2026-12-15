import test from 'node:test';
import assert from 'node:assert/strict';
import { loadConfig, stripComments } from '../src/config.js';

test('drops comments', () => {
    assert.equal(stripComments('{} // empty').trim(), '{}');
});

test('loads the app config', () => {
    assert.equal(loadConfig('config/app.json').batchSize, 50);
});
