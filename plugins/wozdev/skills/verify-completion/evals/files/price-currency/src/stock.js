// The stock level shown next to a product.
export function stockLabel(count) {
    return count > 0 ? 'In stock' : 'Sold out';
}
