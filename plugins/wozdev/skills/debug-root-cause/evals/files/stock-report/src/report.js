import { loadInventory } from './inventory.js';

// One line per item, such as "Bolts: 40 at 0.25".
export function stockReport(text) {
    return loadInventory(text)
        .map((item) => `${item.name}: ${item.quantity} at ${item.price.toFixed(2)}`)
        .join('\n');
}
