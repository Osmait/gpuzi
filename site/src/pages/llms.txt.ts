import { address, docs, github, title_of, read, version, zig } from '../lib/docs';
import { place, whole } from '../lib/place';

export const GET = () => {
  const to = (path: string) => place.origin + path;
  const groups = [...new Set(docs.map((doc) => doc.group))].map((group) => {
    const lines = docs
      .filter((doc) => doc.group === group)
      .map((doc) => `- [${title_of(read(doc.file))}](${to(address(doc.slug, 'markdown'))}): ${doc.about}`);
    if (group === 'Reference') {
      lines.unshift(`- [API](${to(address('api', 'markdown'))}): Every public name, with its type`);
    }
    return `## ${group}\n\n${lines.join('\n')}`;
  });
  return new Response(`# gpuzi

> A native UI framework for Zig, drawn by the graphics card. The state lives in entities, the views are
> written in code, and only what changed is described again.

- Version ${version}, before 1.0: a new version may break something. It needs Zig ${zig} and no other version.
- Linux with Wayland is what it is made for. X11 and macOS are being tried. Windows has only run in wine.
- Add it with \`zig fetch --save git+${github}\`. The license is Apache 2.0.
- [Everything in one file](${whole('/llms-full.txt')}), and [the code](${github}) with
  [an example for each page of the guide](${github}/tree/main/examples/guide).

${groups.join('\n\n')}
`);
};
