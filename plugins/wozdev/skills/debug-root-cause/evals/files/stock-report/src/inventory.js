import { parseCsv } from './csv.js';

// Turns a supplier file into stock items.
export function loadInventory(text) {
    return parseCsv(text).map((row) => ({
        name: row.name,
        quantity: Number(row.quantity),
        price: row.price && Number(row.price),
    }));
}
