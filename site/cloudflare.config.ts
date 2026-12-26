import { defineConfig } from 'cf/config';

// No `entrypoint`: the site is only files, so a visit runs no code of ours.
export default defineConfig({
	worker: {
		name: 'encore-site',
		compatibilityDate: '2026-12-17',
		assets: {
			notFoundHandling: '404-page',
		},
	},
});
