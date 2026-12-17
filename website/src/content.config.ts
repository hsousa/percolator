// The docs (#1413): Starlight pages under src/content/docs/docs/ → /percolator/docs/.
import { defineCollection } from 'astro:content';
import { z } from 'astro/zod';
import { docsLoader } from '@astrojs/starlight/loaders';
import { docsSchema } from '@astrojs/starlight/schema';

export const collections = {
  docs: defineCollection({
    loader: docsLoader(),
    schema: docsSchema({
      extend: z.object({
        // Repo paths (bash patterns, `*` crosses `/`) whose change makes this page stale: scripts/docs/check.sh fails a
        // branch that changes one without the page. Required on every page; `[]` = nothing in the code to follow.
        covers: z.array(z.string().min(1)),
      }),
    }),
  }),
};
