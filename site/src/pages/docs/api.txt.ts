import { read } from '../../lib/docs';

export const GET = () => new Response(read('docs/api.txt'));
