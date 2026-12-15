import test from 'node:test';
import assert from 'node:assert/strict';
import { find, save } from '../src/records.js';

test('finds a saved record', () => {
    save('user', '7', { name: 'Ada' });
    assert.equal(find('user', '7').name, 'Ada');
});
