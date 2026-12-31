import { assertEquals } from '@std/assert';
import { cohort as group, connect as open } from '../../tools/browser/live.ts';
import { key, origin, pause } from './lab.ts';

export function attr(html: string, id: string, name: string) {
  const tag = html.match(new RegExp('<[^>]+ id="' + id + '"[^>]*>'))?.[0];
  const value = tag?.match(new RegExp('data-' + name + '="([^"]+)"'))?.[1];
  if (!value) throw Error('missing attribute ' + id + '/' + name);
  return value;
}

export async function connect(path: string, editor = false) {
  const client = await open(origin + path, {
    setup: editor
      ? async ({ url, cookie, csrf }) => {
        const response = await fetch(url + '/unlock', {
          method: 'POST',
          redirect: 'manual',
          headers: { cookie, origin },
          body: new URLSearchParams({ key, csrf }),
          signal: AbortSignal.timeout(15000),
        });
        assertEquals(response.status, 303);
        return response;
      }
      : undefined,
  });
  return { ...client, field: (id: string, name: string) => attr(client.html(), id, name) };
}

export type Session = Awaited<ReturnType<typeof connect>>;
export function cohort(
  n: number,
  open: (i: number) => Promise<Session>,
  run: (clients: Session[]) => Promise<void>,
) {
  return group(n, open, async (clients) => {
    // Let the 25 ms fleet notifications settle before resetting counters.
    await pause(60);
    await run(clients);
  });
}
