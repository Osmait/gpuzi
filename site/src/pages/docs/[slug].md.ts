import type { APIRoute, GetStaticPaths } from 'astro';
import { type Doc, docs, start, text_of } from '../../lib/docs';

export const getStaticPaths = (() =>
  [start, ...docs].map((doc) => ({ params: { slug: doc.slug }, props: { doc } }))) satisfies GetStaticPaths;

export const GET: APIRoute<{ doc: Doc }> = ({ props }) =>
  new Response(text_of(props.doc, 'markdown'), {
    headers: { 'Content-Type': 'text/markdown; charset=utf-8' },
  });
