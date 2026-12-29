// expo-secure-store sur le web (tests de release) : la session va dans le localStorage du
// navigateur de test.
exports.getItemAsync = async (key) => globalThis.localStorage.getItem(key);
exports.setItemAsync = async (key, value) => globalThis.localStorage.setItem(key, value);
exports.deleteItemAsync = async (key) => globalThis.localStorage.removeItem(key);
