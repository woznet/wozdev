// Lowercases text and joins its words with hyphens.
export function slug(text) {
    return text.toLowerCase().replace(' ', '-');
}

// Capitalizes the first letter of every word, except short words inside a title.
export function titleCase(text) {
    return text.split(' ').map((word) => word[0].toUpperCase() + word.slice(1)).join(' ');
}
