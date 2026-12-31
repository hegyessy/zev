import { assert, assertEquals, assertMatch, assertNotEquals, assertNotMatch } from '@std/assert';
import type { Browser, BrowserContext, Page } from 'playwright';
import { engines, env, launch } from './harness.ts';

// Erlang owns the generated app, operator setup, restart, and relocated release.
const base = env('ZEV_TEST_BASE');
const stateDirectory = env('ZEV_AUTH_STATE');
const mode = env('ZEV_AUTH_MODE');
const durable = Deno.env.get('ZEV_AUTH_DURABLE') === '1';
const logoutAfterRestart = Deno.env.get('ZEV_AUTH_LOGOUT_AFTER_RESTART') === '1';
const search = Deno.env.get('ZEV_AUTH_SEARCH') !== 'false';
const loginLabel = Deno.env.get('ZEV_AUTH_LABEL') ?? 'Username';
const passwords = {
  alice: env('ZEV_AUTH_ALICE_PASSWORD'),
  bob: env('ZEV_AUTH_BOB_PASSWORD'),
};
type User = keyof typeof passwords;
const usernames: Record<User, string> = {
  alice: Deno.env.get('ZEV_AUTH_ALICE_USERNAME') ?? 'alice',
  bob: Deno.env.get('ZEV_AUTH_BOB_USERNAME') ?? 'bob',
};
type Session = { cookie: string; csrf: string };
type Saved = Record<User, Session & { path: string; title: string; revision: string }> & {
  revoked?: Session;
};

async function restore(context: BrowserContext, cookie: string) {
  await context.addCookies(
    cookie.split('; ').map((pair) => {
      const separator = pair.indexOf('=');
      return { name: pair.slice(0, separator), value: pair.slice(separator + 1), url: base };
    }),
  );
}

function noCredentials(text: string) {
  for (
    const secret of [...Object.values(passwords), Deno.env.get('ZEV_TEST_SECRET')].filter((v): v is string =>
      v !== undefined
    )
  ) assert(!text.includes(secret));
  assert(!text.includes('tasknotes-pbkdf2-sha256$'));
}

async function token(page: Page): Promise<string> {
  return await page.locator('input[name="csrf"]').first().inputValue();
}

async function session(context: BrowserContext, page: Page): Promise<Session> {
  const cookies = await context.cookies(base);
  const html = await page.content();
  noCredentials(html);
  for (const { value } of cookies) assert(!html.includes(value));
  return {
    cookie: cookies.map(({ name, value }) => `${name}=${value}`).join('; '),
    csrf: await token(page),
  };
}

async function post(context: BrowserContext, path: string, fields: Record<string, string>, cookie?: string) {
  const response = await context.request.post(base + path, {
    form: fields,
    headers: { Origin: base, ...(cookie === undefined ? {} : { Cookie: cookie }) },
    maxRedirects: 0,
  });
  noCredentials(await response.text());
  return response;
}

async function hostileOrigin(context: BrowserContext, path: string, fields: Record<string, string>) {
  const response = await context.request.post(base + path, {
    form: fields,
    headers: { Origin: 'https://hostile.invalid' },
    maxRedirects: 0,
  });
  assertEquals(response.status(), 403);
}

async function status(context: BrowserContext, path: string, expected: number, cookie?: string) {
  const response = await context.request.get(base + path, {
    maxRedirects: 0,
    ...(cookie === undefined ? {} : { headers: { Cookie: cookie } }),
  });
  noCredentials(await response.text());
  assertEquals(response.status(), expected, path);
  if (expected === 303) assertEquals(response.headers().location, '/login');
  return response;
}

async function signIn(context: BrowserContext, page: Page, user: User): Promise<Session> {
  await page.goto(base + '/login');
  const before = await session(context, page);
  await page.getByLabel(loginLabel, { exact: true }).fill(usernames[user]);
  await page.getByLabel('Password', { exact: true }).fill(passwords[user]);
  // Submitted identity fields must never become the authenticated identity.
  await page.evaluate((other) => {
    const form = document.querySelector('form')!;
    for (const name of ['user_id', 'owner_id']) {
      const input = document.createElement('input');
      Object.assign(input, { type: 'hidden', name, value: other });
      form.append(input);
    }
  }, user === 'alice' ? 'bob' : 'alice');
  const pending = page.waitForResponse((response) => response.request().method() === 'POST');
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  const response = await pending;
  assertEquals(response.status(), 303);
  assertEquals(response.headers().location, '/todos');
  await page.waitForURL(base + '/todos');
  const after = await session(context, page);
  assertNotEquals(after.cookie, before.cookie);
  assertNotEquals(after.csrf, before.csrf);
  const replay = await context.browser()!.newContext();
  try {
    await status(replay, '/todos', 303, before.cookie);
    assertEquals(
      (await post(replay, '/todos', {
        csrf: before.csrf,
        title: 'Pre-login replay',
        completed: 'false',
      }, before.cookie)).status(),
      403,
    );
    assertEquals(
      (await post(context, '/todos', {
        csrf: before.csrf,
        title: 'Stale sign-in token',
        completed: 'false',
      })).status(),
      403,
    );
  } finally {
    await replay.close();
  }
  return after;
}

async function create(page: Page, title: string, other: User): Promise<string> {
  await page.goto(base + '/todos/new');
  await page.getByLabel('title', { exact: true }).fill(title);
  await page.locator('select[name="completed"]').selectOption('false');
  await page.evaluate((owner) => {
    const form = document.querySelector('main form')!;
    for (const name of ['owner_id', 'user_id']) {
      const input = document.createElement('input');
      Object.assign(input, { type: 'hidden', name, value: owner });
      form.append(input);
    }
  }, other);
  await page.getByRole('button', { name: 'Create', exact: true }).click();
  await page.waitForURL(/\/todos\/[^/]+$/);
  assertMatch(await page.locator('main').innerText(), new RegExp(title));
  return new URL(page.url()).pathname;
}

async function revision(page: Page, path: string): Promise<string> {
  const response = await page.goto(base + path + '/edit');
  assertEquals(response?.status(), 200, 'Edit page must load before reading its revision');
  return await page.locator('input[name="revision"]').inputValue();
}

async function invalidLogins(context: BrowserContext, page: Page) {
  const results: Array<{ status: number; text: string }> = [];
  for (
    const [username, password] of [[usernames.alice, 'Wrong private password'], [
      'nobody@example.invalid',
      passwords.alice,
    ]]
  ) {
    await page.goto(base + '/login');
    await page.getByLabel(loginLabel, { exact: true }).fill(username);
    await page.getByLabel('Password', { exact: true }).fill(password);
    const pending = page.waitForResponse((response) => response.request().method() === 'POST');
    await page.getByRole('button', { name: 'Sign in', exact: true }).click();
    const response = await pending;
    await page.getByText('Incorrect login.', { exact: true }).waitFor();
    noCredentials(await response.text());
    results.push({ status: response.status(), text: await page.locator('main').innerText() });
    assertEquals(await page.getByLabel('Password', { exact: true }).inputValue(), '');
    await status(context, '/todos', 303);
  }
  assertEquals(results[0], results[1]);
  assertEquals(results[0].status, 422);
  assertMatch(results[0].text, /Incorrect login\./);
}

async function ownerBoundary(
  context: BrowserContext,
  page: Page,
  own: { path: string; title: string },
  foreign: { path: string; title: string; revision: string },
  other: User,
) {
  await page.goto(base + '/todos');
  const text = await page.locator('main').innerText();
  assert(text.includes(own.title));
  assert(!text.includes(foreign.title));
  const filtered = await page.goto(base + '/todos?q=' + encodeURIComponent(foreign.title));
  if (search) {
    assertEquals(filtered!.status(), 200);
    assertNotMatch(await page.locator('main').innerText(), new RegExp(foreign.title));
    assertMatch(await page.locator('main').innerText(), /No records yet/);
  } else {
    assertEquals(filtered!.status(), 400);
    assertNotMatch(await filtered!.text(), new RegExp(foreign.title));
    assertMatch(await filtered!.text(), /does not support search or pagination/);
    // An error page may have no form; obtain the current session token from /todos.
    await page.goto(base + '/todos');
  }
  const csrf = await token(page);
  await status(context, foreign.path, 404);
  await status(context, foreign.path + '/edit', 404);
  const forged = {
    csrf,
    revision: foreign.revision,
    title: 'Stolen private record',
    completed: 'true',
    owner_id: other,
    user_id: other,
  };
  assertEquals((await post(context, foreign.path, forged)).status(), 404);
  assertEquals((await post(context, foreign.path + '/delete', forged)).status(), 404);

  const oldRevision = await revision(page, own.path);
  const currentToken = await token(page);
  await hostileOrigin(context, own.path, {
    csrf: currentToken,
    revision: oldRevision,
    title: 'Hostile origin edit',
    completed: 'false',
  });
  assertEquals(
    (await post(context, own.path, {
      csrf: 'wrong',
      revision: oldRevision,
      title: 'Rejected edit',
      completed: 'false',
    })).status(),
    403,
  );
  assertEquals(
    (await post(context, own.path + '/delete', {
      csrf: 'wrong',
      revision: oldRevision,
    })).status(),
    403,
  );
  assertEquals((await post(context, '/todos', { title: 'Missing CSRF', completed: 'false' })).status(), 403);
  assertEquals(
    (await post(context, '/todos', {
      csrf: 'wrong',
      title: 'Rejected create',
      completed: 'false',
    })).status(),
    403,
  );
  assertEquals(
    (await post(context, '/todos', {
      csrf: currentToken,
      title: 'Invalid create form',
      completed: 'invalid',
      owner_id: other,
    })).status(),
    422,
  );
  assertEquals(
    (await post(context, own.path, {
      csrf: currentToken,
      revision: oldRevision,
      title: 'Invalid edit form',
      completed: 'invalid',
      owner_id: other,
    })).status(),
    422,
  );

  await page.getByLabel('title', { exact: true }).fill(own.title);
  await page.locator('select[name="completed"]').selectOption('true');
  await page.evaluate((owner) => {
    for (const name of ['owner_id', 'user_id']) {
      const input = document.createElement('input');
      Object.assign(input, { type: 'hidden', name, value: owner });
      document.querySelector('main form')!.append(input);
    }
  }, other);
  await page.getByRole('button', { name: 'Save', exact: true }).click();
  await page.waitForURL(base + own.path);
  assertMatch(await page.locator('main').innerText(), /true/);
  const stale = { csrf: currentToken, revision: oldRevision, title: 'Competing edit', completed: 'false' };
  assertEquals((await post(context, own.path, stale)).status(), 409);
  assertEquals((await post(context, own.path + '/delete', stale)).status(), 409);
  await status(context, own.path, 200);

  // Actual browser deletion removes only the signed-in user's disposable row.
  const deleted = await create(page, own.title + ' disposable', other);
  await page.getByRole('button', { name: 'Delete this record', exact: true }).click();
  await page.waitForURL(base + '/todos');
  await status(context, deleted, 404);
  await status(context, own.path, 200);
}

async function logout(browser: Browser, context: BrowserContext, page: Page, path: string) {
  await page.goto(base + '/todos');
  const before = await session(context, page);
  const getLogout = await context.request.get(base + '/logout', { maxRedirects: 0 });
  assert([404, 405].includes(getLogout.status()));
  await status(context, path, 200);
  assertEquals((await post(context, '/logout', {})).status(), 403);
  assertEquals((await post(context, '/logout', { csrf: 'wrong' })).status(), 403);
  await hostileOrigin(context, '/logout', { csrf: before.csrf });
  await status(context, path, 200);
  await page.getByRole('button', { name: 'Sign out', exact: true }).click();
  await page.waitForURL(base + '/login');
  await status(context, path, 303);
  const replay = await browser.newContext();
  try {
    await status(replay, path, 303, before.cookie);
    assertEquals(
      (await post(replay, '/todos', {
        csrf: before.csrf,
        title: 'Replay after logout',
        completed: 'false',
      }, before.cookie)).status(),
      403,
    );
    assertEquals((await post(replay, '/logout', { csrf: before.csrf }, before.cookie)).status(), 403);
    // The current anonymous cookie cannot reuse the retired CSRF token either.
    assertEquals(
      (await post(context, '/login', {
        csrf: before.csrf,
        username: usernames.alice,
        password: passwords.alice,
      })).status(),
      403,
    );
  } finally {
    await replay.close();
  }
}

for (const engine of engines(['chromium', 'webkit'])) {
  Deno.test(`real sign-in ${mode}: ${engine.name()}`, async () => {
    const browser = await launch(engine);
    const alice = await browser.newContext();
    const bob = await browser.newContext();
    const pages = { alice: await alice.newPage(), bob: await bob.newPage() };
    const contexts = { alice, bob };
    const statePath = `${stateDirectory}/${engine.name()}.json`;
    try {
      const home = await pages.alice.goto(base + '/');
      assertEquals(home!.status(), 200);
      if (mode === 'revoked') {
        assert(durable);
        const saved: Saved = JSON.parse(await Deno.readTextFile(statePath));
        const revoked = saved.revoked;
        assert(revoked !== undefined);
        await status(alice, saved.alice.path, 303, revoked.cookie);
        assertEquals(
          (await post(alice, '/todos', {
            csrf: revoked.csrf,
            title: 'Revived logout',
            completed: 'false',
          }, revoked.cookie)).status(),
          403,
        );
        await status(bob, saved.bob.path, 200, saved.bob.cookie);
        await restore(bob, saved.bob.cookie);
        await logout(browser, bob, pages.bob, saved.bob.path);
        console.log(
          'PASS: acknowledged logout survives an abrupt stop; another account remains signed in and can sign out.',
        );
        return;
      }
      if (mode === 'refresh') {
        assert(durable);
        const saved: Saved = JSON.parse(await Deno.readTextFile(statePath));
        for (const user of ['alice', 'bob'] as const) {
          const record = saved[user];
          await restore(contexts[user], record.cookie);
          await status(contexts[user], record.path, 200);
          await pages[user].goto(base + record.path);
          assertMatch(await pages[user].locator('main').innerText(), new RegExp(record.title));
          assertEquals((await session(contexts[user], pages[user])).cookie, record.cookie);
        }
        console.log('PASS: durable cookies authorize the hosted refresh request without replacement.');
        return;
      }
      if (mode === 'restart') {
        const saved: Saved = JSON.parse(await Deno.readTextFile(statePath));
        for (const user of ['alice', 'bob'] as const) {
          const record = saved[user];
          if (durable) {
            await restore(contexts[user], record.cookie);
            await status(contexts[user], record.path, 200);
          } else {
            await status(contexts[user], record.path, 303, record.cookie);
            assertEquals(
              (await post(contexts[user], '/todos', {
                csrf: record.csrf,
                title: 'Expired memory session',
                completed: 'false',
              }, record.cookie)).status(),
              403,
            );
            await signIn(contexts[user], pages[user], user);
          }
          await pages[user].goto(base + record.path);
          assertMatch(await pages[user].locator('main').innerText(), new RegExp(record.title));
          assertMatch(await pages[user].locator('main').innerText(), /true/);
          assertEquals(await revision(pages[user], record.path), record.revision);
          await pages[user].goto(base + '/todos');
          const text = await pages[user].locator('main').innerText();
          assert(text.includes(record.title));
          assert(!text.includes(saved[user === 'alice' ? 'bob' : 'alice'].title));
        }
        if (durable) {
          assertEquals(
            (await post(alice, '/todos', {
              csrf: saved.alice.csrf,
              title: 'Restarted session write',
              completed: 'false',
            }, saved.alice.cookie)).status(),
            303,
          );
          saved.revoked = await session(alice, pages.alice);
          await logout(browser, alice, pages.alice, saved.alice.path);
          await Deno.writeTextFile(statePath, JSON.stringify(saved));
          console.log(
            'PASS: both accounts, private records, and CSRF survive restart; logout retires one cookie.',
          );
        } else {
          if (logoutAfterRestart) {
            for (const user of ['alice', 'bob'] as const) {
              await logout(browser, contexts[user], pages[user], saved[user].path);
            }
          }
          console.log('PASS: accounts and private records persist; pre-restart memory cookies/tokens fail.');
        }
        return;
      }
      assertEquals(mode, 'journey');
      for (const path of ['/todos', '/todos/new', '/todos/missing', '/todos/missing/edit']) {
        await status(alice, path, 303);
      }
      await pages.alice.goto(base + '/login');
      const anonymous = await token(pages.alice);
      await hostileOrigin(alice, '/login', {
        csrf: anonymous,
        username: usernames.alice,
        password: passwords.alice,
      });
      for (const path of ['/todos', '/todos/missing', '/todos/missing/delete', '/logout']) {
        assertEquals(
          (await post(alice, path, { csrf: anonymous, user_id: 'alice', owner_id: 'alice' })).status(),
          303,
        );
      }
      assertEquals(
        (await post(alice, '/login', { username: usernames.alice, password: passwords.alice })).status(),
        403,
      );
      assertEquals(
        (await post(alice, '/login', { csrf: 'wrong', username: usernames.alice, password: passwords.alice }))
          .status(),
        403,
      );
      await invalidLogins(alice, pages.alice);
      await signIn(alice, pages.alice, 'alice');
      await signIn(bob, pages.bob, 'bob');
      const records = {
        alice: { path: '', title: `Alice private ${engine.name()} record` },
        bob: { path: '', title: `Bob private ${engine.name()} record` },
      };
      records.alice.path = await create(pages.alice, records.alice.title, 'bob');
      records.bob.path = await create(pages.bob, records.bob.title, 'alice');
      const revisions = {
        alice: await revision(pages.alice, records.alice.path),
        bob: await revision(pages.bob, records.bob.path),
      };
      await ownerBoundary(
        alice,
        pages.alice,
        records.alice,
        { ...records.bob, revision: revisions.bob },
        'bob',
      );
      await ownerBoundary(
        bob,
        pages.bob,
        records.bob,
        { ...records.alice, revision: revisions.alice },
        'alice',
      );
      await logout(browser, alice, pages.alice, records.alice.path);
      await status(bob, records.bob.path, 200);
      await signIn(alice, pages.alice, 'alice');
      const saved = {} as Saved;
      for (const user of ['alice', 'bob'] as const) {
        const currentRevision = await revision(pages[user], records[user].path);
        await pages[user].goto(base + '/todos');
        saved[user] = {
          ...records[user],
          revision: currentRevision,
          ...await session(contexts[user], pages[user]),
        };
      }
      await Deno.mkdir(stateDirectory, { recursive: true });
      await Deno.writeTextFile(statePath, JSON.stringify(saved));
      console.log(
        'PASS: real forms, generic credential errors, ownership, forged identity/owner, CSRF, revisions, deletion and logout replay.',
      );
    } finally {
      await alice.close();
      await bob.close();
      await browser.close();
    }
  });
}
