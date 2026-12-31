// Which documents of the repository the site has, and where their links go. The `.md` files stay the
// only source: a page and its `.md` come out of the same text.
import { existsSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { at } from './place';

export const root = path.resolve(process.cwd(), '..');
if (!existsSync(path.join(root, 'build.zig.zon'))) {
  throw new Error('build the site from its folder, inside of the repository');
}

export const github = 'https://github.com/Osmait/gpuzi';
export const read = (file: string) => readFileSync(path.join(root, file), 'utf8');

export const version = /\.version = "([^"]+)"/.exec(read('build.zig.zon'))![1];
export const zig = /\.minimum_zig_version = "([^"]+)"/.exec(read('build.zig.zon'))![1];

export type Doc = { slug: string; file: string; group: string; label: string; about: string };

const guide_index = 'docs/guide/README.md';

/** The table of the guide says which pages there are, in which order and what each is about. */
function guide(): Doc[] {
  const rows = read(guide_index).matchAll(/^\| \[(\w+)\.md\]\(\1\.md\) \| (.+) \|$/gm);
  const docs = [...rows].map(([, slug, about]) => ({
    slug,
    file: `docs/guide/${slug}.md`,
    group: 'Guide',
    label: slug[0].toUpperCase() + slug.slice(1),
    about: about.replaceAll('`', ''),
  }));
  if (docs.length === 0) throw new Error(`${guide_index} has no table of pages`);
  return docs;
}

const inside = 'Working on gpuzi';
export const docs: Doc[] = [
  ...guide(),
  {
    slug: 'migrating',
    file: 'docs/migrating.md',
    group: 'Reference',
    label: 'New versions',
    about: 'What to change in an app when it moves to a newer gpuzi',
  },
  {
    slug: 'contributing',
    file: 'CONTRIBUTING.md',
    group: inside,
    label: 'Contributing',
    about: 'How to send a change',
  },
  {
    slug: 'architecture',
    file: 'docs/ARCHITECTURE.md',
    group: inside,
    label: 'Architecture',
    about: 'The layers, and what each may use',
  },
  {
    slug: 'style',
    file: 'docs/STYLE.md',
    group: inside,
    label: 'Style',
    about: 'How the code is written',
  },
  {
    slug: 'testing',
    file: 'docs/TESTING.md',
    group: inside,
    label: 'Testing',
    about: 'What is checked, and how',
  },
];

export const start: Doc = {
  slug: 'index',
  file: guide_index,
  group: 'Guide',
  label: 'Guide',
  about: 'Making an app with gpuzi, from an empty folder to a package',
};

export const guide_docs = docs.filter((doc) => doc.group === 'Guide');
export const title_of = (text: string) => /^# (.+)$/m.exec(text)![1].replaceAll('`', '');

/** Where a document is on the site, as a page or as Markdown. */
export function address(slug: string, as: 'page' | 'markdown') {
  if (slug === 'api') return as === 'page' ? at('/docs/api/') : at('/docs/api.txt');
  if (as === 'markdown') return at(`/docs/${slug}.md`);
  return at(slug === 'index' ? '/docs/' : `/docs/${slug}/`);
}

const by_address = new Map([start, ...docs].map((doc) => [address(doc.slug, 'page'), doc]));

function link(from: string, target: string, as: 'page' | 'markdown') {
  if (target.startsWith('#') || /^[a-z]+:/.test(target)) return target;
  const [name, part] = target.split('#');
  const file = path.posix.normalize(path.posix.join(path.posix.dirname(from), name));
  const after = part ? `#${part}` : '';
  if (file === 'docs/api.txt') return address('api', as);
  const doc = [start, ...docs].find((each) => each.file === file);
  if (doc) return address(doc.slug, as) + after;
  const full = path.join(root, file);
  if (!existsSync(full)) throw new Error(`${from}: a link goes to ${target}, which is not there`);
  const kind = statSync(full).isDirectory() ? 'tree' : 'blob';
  return `${github}/${kind}/main/${file}${after}`;
}

/** The text of a document with its links as they are on the site. */
export function text_of(doc: Doc, as: 'page' | 'markdown') {
  let named = '';
  const pieces = read(doc.file).split(/^(```[^]*?^```$)/m);
  const out = pieces.map((piece) => {
    if (piece.startsWith('```')) return piece;
    let text = piece.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, said, to) => {
      const there = link(doc.file, to, as);
      // Here a page has a title, and not the name of its file.
      const page = as === 'page' && /^\w+\.md$/.test(said) && by_address.get(there);
      return `[${page ? title_of(read(page.file)) : said}](${there})`;
    });
    if (as === 'markdown') return text;
    // The program that a piece of code comes from is said once, until it is another one.
    text = text.replace(/^<!-- from (\S+) -->\n/gm, (_, file) => {
      if (file === named) return '';
      named = file;
      const kind = `${github}/blob/main/${file}`;
      return `<p class="from">From <a href="${kind}">${file}</a></p>\n\n`;
    });
    return text;
  });
  return out.join('');
}
