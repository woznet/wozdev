import test from 'node:test';
import assert from 'node:assert/strict';
import { parseCsv } from '../src/csv.js';
import { stockReport } from '../src/report.js';

test('hidden: Windows line endings leave no trace in names or values', () => {
    assert.deepEqual(parseCsv('a,b\r\n1,2\r\n3,4\r\n'), [{ a: '1', b: '2' }, { a: '3', b: '4' }]);
    assert.deepEqual(parseCsv('a,b\n1,2\n'), [{ a: '1', b: '2' }]);
});

test('hidden: the report shows the real price', () => {
    assert.equal(stockReport('name,quantity,price\r\nWashers,12,0.10\r\n'), 'Washers: 12 at 0.10');
});
