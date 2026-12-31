import { read } from './docs';

export type Entry = { id: string; name: string; kind: string; lines: string[] };

/** Every public name, from the list that `zig build api` holds against the code. */
export function api(): { intro: string; entries: Entry[] } {
  const [intro, ...blocks] = read('docs/api.txt').trimEnd().split(/\n(?=\S)/);
  const ids = new Set<string>();
  const entries = blocks.map((block) => {
    const [head, ...lines] = block.trimEnd().split('\n');
    const cut = head.indexOf(': ');
    const name = cut < 0 ? head : head.slice(0, cut);
    const id = name.replace(/^gpuzi\./, '').replace(/[^\w.]+/g, '-').replace(/-+$/, '');
    if (ids.has(id)) throw new Error(`docs/api.txt has ${name} twice`);
    ids.add(id);
    const kind = cut < 0 ? '' : head.slice(cut + 2);
    return { id, name, kind, lines: lines.map((line) => line.replace(/^ {2}/, '')) };
  });
  return { intro: intro.trim(), entries };
}
