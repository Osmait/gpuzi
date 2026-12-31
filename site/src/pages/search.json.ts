import { getEntry } from 'astro:content';
import { api } from '../lib/api';
import { address, docs, start } from '../lib/docs';

/** One row for each part of a page: where it is, its page, its title and its words. */
type Row = [url: string, page: string, title: string, words: string];

const plain = (text: string) =>
  text
    .replace(/<[^>]+>/g, ' ')
    .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
    .replace(/^```\w*$|[`*|#\u2500-\u257f]+|-{3,}/gm, ' ')
    .replace(/\s+/g, ' ')
    .trim();

export async function GET() {
  const rows: Row[] = [];
  // In the order of the guide: of two parts that are as good, the first one is shown first.
  for (const { slug } of [start, ...docs]) {
    const { data, body, rendered } = (await getEntry('docs', slug))!;
    const headings = rendered!.metadata!.headings!;
    const parts = body!.replace(/^```[^]*?^```$/gm, (code) => code.replace(/^#/gm, ' #'));
    const texts = parts.split(/^#{1,6} .+$/m).slice(1);
    if (texts.length !== headings.length) throw new Error(`${data.file}: parts without a title`);
    headings.forEach((heading, index) => {
      const at = index === 0 ? '' : `#${heading.slug}`;
      rows.push([address(data.slug, 'page') + at, data.title, heading.text, plain(texts[index])]);
    });
  }
  for (const entry of api().entries) {
    rows.push([`${address('api', 'page')}#${entry.id}`, 'API', entry.name, entry.lines.join(' ')]);
  }
  return new Response(JSON.stringify(rows), { headers: { 'Content-Type': 'application/json' } });
}
