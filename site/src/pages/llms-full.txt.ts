import { address, docs, read, text_of } from '../lib/docs';
import { place } from '../lib/place';

export const GET = () => {
  const pages = docs.map((doc) => {
    const text = text_of(doc, 'markdown').replaceAll('](/', `](${place.origin}/`);
    return `<!-- ${place.origin}${address(doc.slug, 'markdown')} -->\n\n${text.trim()}`;
  });
  pages.push(`# API\n\n\`\`\`\n${read('docs/api.txt').trim()}\n\`\`\``);
  return new Response(`${pages.join('\n\n')}\n`);
};
