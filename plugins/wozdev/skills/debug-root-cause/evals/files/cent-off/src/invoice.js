import { roundCents } from './money.js';

// Adds up an invoice. See docs/invoices.md for the rules.
export function invoiceTotals(lines, taxRate) {
    let subtotal = 0;
    let tax = 0;
    for (const line of lines) {
        const amount = line.price * line.quantity;
        subtotal += amount;
        tax += roundCents(amount * taxRate);
    }
    return { subtotal: roundCents(subtotal), tax: roundCents(tax), total: roundCents(subtotal + tax) };
}
