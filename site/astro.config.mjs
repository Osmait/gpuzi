import { satteri } from '@astrojs/markdown-satteri';
import { defineConfig } from 'astro/config';
import { night } from './src/lib/night.ts';

// Vercel says where the site is. Somewhere else, `SITE_URL` does.
const host = process.env.VERCEL_PROJECT_PRODUCTION_URL;
const site = process.env.SITE_URL ?? (host ? `https://${host}` : 'http://localhost:4321');

export default defineConfig({
  site,
  trailingSlash: 'always',
  markdown: {
    // The documents are shown as they are written: no curly quotes in what somebody may copy.
    processor: satteri({ features: { smartPunctuation: false } }),
    shikiConfig: { theme: night },
  },
});
