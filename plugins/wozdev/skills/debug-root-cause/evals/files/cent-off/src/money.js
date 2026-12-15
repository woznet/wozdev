// Rounds an amount to whole cents. The small correction is needed because 1.005 * 100 is 100.49999999999999.
export function roundCents(amount) {
    return Math.round((amount + Number.EPSILON) * 100) / 100;
}
