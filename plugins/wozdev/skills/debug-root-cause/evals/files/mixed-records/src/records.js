const store = new Map();

function keyFor(type, id) {
    return `${type}:${id}`;
}

export function save(type, id, record) {
    store.set(keyFor(type, id), record);
}

export function find(type, id) {
    return store.get(keyFor(type, id));
}
