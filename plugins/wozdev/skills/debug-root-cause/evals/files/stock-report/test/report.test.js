import test from 'node:test';
import assert from 'node:assert/strict';
import { stockReport } from '../src/report.js';

test('reports our own stock file', () => {
    assert.equal(stockReport('name,quantity,price\nBolts,40,0.25\n'), 'Bolts: 40 at 0.25');
});

test('reports the new supplier file', () => {
    assert.match(stockReport('name,quantity,price\r\nWashers,12,0.10\r\n'), /^Washers: 12 at /);
});
