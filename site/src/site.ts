// Facts the whole site shares. Change them here.

export const title = 'Encore, an agent for Mac and iOS';
export const description = 'An agent for Mac and iOS.';

/** Where the code can be downloaded. Once it is filled in, the footer links to it. */
export const repo = 'https://github.com/samikh-git/encore';

/** Where this site is online, such as https://example.com. With `repo`, it turns on the Install page and /install.sh. */
export const address = 'https://encore.samikh.dev';
export const install = Boolean(repo && address);

/** The pages that explain how a part works, in the order of the home page. The footer lists them too. */
export const details = [
	{ href: '/memory/', name: 'Memory' },
	{ href: '/safety/', name: 'Safety' },
	{ href: '/accessibility/', name: 'Accessibility' },
	{ href: '/privacy/', name: 'Privacy' },
];
