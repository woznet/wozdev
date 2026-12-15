import { rates } from './vendor/rates.js';

// Converts an amount in EUR to another currency.
export function fromEuro(amount, currency) {
    const rate = rates[currency];
    if (rate === undefined) {
        throw new RangeError(`Unknown currency: ${currency}`);
    }
    return Math.round(amount * rate * 100) / 100;
}
