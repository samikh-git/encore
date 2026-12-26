// @ts-check
import cloudflare from '@astrojs/cloudflare';
import { defineConfig } from 'astro/config';

// Every page is built ahead of time, so nothing runs on a server. Sessions and the image service would
// each make `cf deploy` add something to the Cloudflare account that this site doesn't use.
export default defineConfig({
	adapter: cloudflare({ imageService: 'compile' }),
	session: false,
});
