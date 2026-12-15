// The label above a page of search results, such as "11-20 of 25".
export function pageLabel(page, size, total) {
    if (total === 0) {
        return 'No results';
    }
    const first = (page - 1) * size + 1;
    const last = page * size;
    return `${first}-${last} of ${total}`;
}
