// Preserve bookmarks that opened a specific section of the old Windows guide.
const topics = new Set([
  'install', 'open', 'folders', 'organize', 'background', 'review', 'watch',
  'duplicates', 'titles', 'ollama', 'translation', 'catalogs', 'ratings', 'categories',
  'open-pairing', 'transfer',
]);
const section = location.hash.slice(1);
location.replace(topics.has(section) ? '../support/windows/#' + section : '../download/');
