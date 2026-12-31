import { satteri } from '@astrojs/markdown-satteri';
import { defineConfig } from 'astro/config';
import { night } from './src/lib/night.ts';
import { place } from './src/lib/place.ts';

export default defineConfig({
  site: place.origin,
  base: place.pathname,
  trailingSlash: 'always',
  markdown: {
    // The documents are shown as they are written: no curly quotes in what somebody may copy.
    processor: satteri({ features: { smartPunctuation: false } }),
    shikiConfig: { theme: night },
  },
});
