import type { APIRoute } from 'astro';
import { address, docs, read, text_of } from '../lib/docs';

export const GET: APIRoute = ({ site }) => {
  const absolute = (text: string) => text.replaceAll('](/', `](${new URL('/', site).href}`);
  const pages = docs.map((doc) => {
    const from = new URL(address(doc.slug, 'markdown'), site).href;
    return `<!-- ${from} -->\n\n${absolute(text_of(doc, 'markdown')).trim()}`;
  });
  pages.push(`# API\n\n\`\`\`\n${read('docs/api.txt').trim()}\n\`\`\``);
  return new Response(`${pages.join('\n\n')}\n`);
};
