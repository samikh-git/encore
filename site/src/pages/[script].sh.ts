// /install.sh: the project's own installer, with the address of the code filled in. Only there once site.ts has both addresses.
import type { APIRoute, GetStaticPaths } from 'astro';
import script from '../../../install.sh?raw';
import { install, repo } from '../site';

export const getStaticPaths = (() => (install ? [{ params: { script: 'install' } }] : [])) satisfies GetStaticPaths;

export const GET: APIRoute = () => {
	const empty = 'repo=""\n';
	if (script.split(empty).length !== 2) throw new Error('install.sh has no single empty repo line to fill in');
	if (!/^https:\/\/[\w./-]+$/.test(repo)) throw new Error('repo in site.ts has to be a plain https address');
	return new Response(script.replace(empty, `repo="${repo.replace(/\/$/, '')}"\n`), {
		headers: { 'Content-Type': 'text/plain; charset=utf-8' },
	});
};
