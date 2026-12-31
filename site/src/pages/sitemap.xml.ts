import { address, docs, start } from '../lib/docs';
import { at, place } from '../lib/place';

export const GET = () => {
  const paths = [at('/'), address('api', 'page'), ...[start, ...docs].map((doc) => address(doc.slug, 'page'))];
  const urls = paths.map((path) => `<url><loc>${place.origin}${path}</loc></url>`).join('');
  return new Response(
    `<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">${urls}</urlset>`,
    { headers: { 'Content-Type': 'application/xml' } },
  );
};
