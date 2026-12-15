const COUPONS = { SAVE10: 0.1, SAVE25: 0.25 };
const FREE_SHIPPING_FROM = 10000;
const SHIPPING = 800;

// Adds up a cart. Prices are in whole cents.
export function priceCart(items, coupon) {
    const subtotal = items.reduce((sum, item) => sum + item.price * item.quantity, 0);
    const discount = Math.round(subtotal * (COUPONS[coupon] ?? 0));
    const total = subtotal - discount;
    const shipping = subtotal >= FREE_SHIPPING_FROM ? 0 : SHIPPING;
    return { subtotal, discount, total, shipping };
}
