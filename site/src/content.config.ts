import { defineCollection } from 'astro:content';
import { z } from 'astro/zod';
import { docs, start, text_of, title_of } from './lib/docs';

export const collections = {
  docs: defineCollection({
    loader: {
      name: 'documents-of-the-repository',
      async load({ store, renderMarkdown, generateDigest }) {
        store.clear();
        for (const doc of [start, ...docs]) {
          const body = text_of(doc, 'page');
          const data = { ...doc, title: title_of(body) };
          const rendered = await renderMarkdown(body);
          store.set({ id: doc.slug, data, body, rendered, digest: generateDigest(body) });
        }
      },
    },
    schema: z.object({
      slug: z.string(),
      file: z.string(),
      group: z.string(),
      label: z.string(),
      about: z.string(),
      title: z.string(),
    }),
  }),
};
