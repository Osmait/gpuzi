// Where the site is. GitHub Pages has it in a folder, so every address inside of it goes through `at`.
export const place = new URL(process.env.SITE_URL ?? 'https://osmait.github.io/gpuzi/');
if (!place.pathname.endsWith('/')) throw new Error('SITE_URL has to end with a slash');

/** `/docs/` as it is said from any page. */
export const at = (path: string) => place.pathname + path.slice(1);
/** The same with the name of the computer that serves it, for who reads it somewhere else. */
export const whole = (path: string) => new URL(at(path), place).href;
