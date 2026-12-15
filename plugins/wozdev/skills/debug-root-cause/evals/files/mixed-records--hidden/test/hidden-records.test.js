import test from 'node:test';
import assert from 'node:assert/strict';
import { find, save } from '../src/records.js';

test('hidden: type and id cannot run together', () => {
    save('plan', '12', 'plan 12');
    save('plan1', '2', 'plan1 2');
    assert.equal(find('plan', '12'), 'plan 12');
    assert.equal(find('plan1', '2'), 'plan1 2');
});

test('hidden: later changes are kept', () => {
    assert.equal(find('plan', 'none'), null);
    for (let id = 0; id < 1001; id++) {
        save('bulk', String(id), id);
    }
    assert.equal(find('plan', '12'), null);
});
