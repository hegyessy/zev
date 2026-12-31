"""Build an ephemeral Commons lab. Never modify framework sources or installed assets."""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[2]
source = root / 'experiments/collections'
mode, case, *args = sys.argv[1:]
assert mode in ('html', 'live')
if case == 'faults' and mode != 'live':
    raise SystemExit('Run the collection fault probes in live mode.')
browser_cases = ('browser', 'faults', 'mixed', 'scroll', 'contracts')
assert case in browser_cases + ('burst', 'paced', 'inbox_stress', 'sparse', 'test', 'frames')
if os.getenv('DOM'):
    raise SystemExit('Unset DOM to test the client.')
os.environ['COLLECTIONS'] = mode

def replace(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError('Check overlay against current source: ' + old)
    return text.replace(old, new)

def edit(file, *pairs):
    text = file.read_text()
    for old, new in pairs:
        text = replace(text, old, new)
    file.write_text(text)

def copy_files(folder, dest, patterns):
    dest.mkdir(parents=True, exist_ok=True)
    for pat in patterns:
        for f in folder.glob(pat):
            shutil.copy(f, dest / f.name)

def build(tmp):
    (tmp / '_build').symlink_to(root / '_build', target_is_directory=True)
    common = tmp / 'experiments/commons'
    driver = tmp / 'tools/browser'
    copy_files(root / 'experiments/commons', common, ['*.erl','*.js','*.css','*.ts','run'])
    copy_files(source, common, ['*.erl'])
    if case == 'inbox_stress' and os.getenv('STAMP') == 'none':
        edit(common / 'inbox.erl', ('version := V, role := Role, rows := Rows', 'role := Role, rows := Rows'),
             ("'data-version' => num(V),", ''))
    copy_files(source, tmp / 'experiments/collections', ['*.ts'])
    copy_files(root / 'tools/browser', driver, ['deno.*','harness.ts','live.ts'])

    # Keep the control's markup identical. Only the row renderer changes.
    plain = ('Count >= 16', 'false')
    if case == 'test':
        shutil.copy(common / 'board.erl', common / 'plain_board.erl')
        edit(common / 'plain_board.erl', ('-module(board).', '-module(plain_board).'), plain)
    if mode == 'html':
        edit(common / 'board.erl', plain)
        edit(common / 'inbox.erl',
             ('    Items = [{N, Row} || #{id := N} = Row <- Rows],\n', ''),
             ('zev_html:raw(zev_live:rows({inbox, Role}, Items, fun(Row) -> zev_html:render(ticket(Row)) end))',
              '[ticket(Row) || Row <- Rows]'))

    edit(common / 'run',
        ('{ok, _} = zev:start(commons),', '''case Args of ["lab"] -> inbox:start(); _ -> ok end,
    {ok, _} = zev:start(commons),'''),
        ('[world_tests, board_tests, pulse_tests]', '[collection_tests, inbox_tests]'),
        ('"status\\n" ->', '''"observe\\n" ->
            ok = zev_metrics:detach(),
            ok = zev_metrics:attach(),
            output(#{}), loop();
        "metrics\\n" -> output(zev_metrics:snapshot()), loop();
        "inbox " ++ Op -> output(inbox:command(string:trim(Op))), loop();
        "status\\n" ->'''))
    edit(common / 'commons.erl', ('++ board:routes()', '++ inbox:routes() ++ board:routes()'))
    if case in browser_cases:
        browser(tmp, common)
    workload(common)

def browser(tmp, common):
    # Instrument only the timer, disconnect and frame interception points.
    assets = root / 'apps/zev_live/priv'
    if case == 'contracts':
        copy_files(assets, tmp / 'apps/zev_live/priv', ['zev-morph.js', 'zev-live.js'])
        return
    morph = (assets / 'zev-morph.js').read_text()
    js = (assets / 'zev-live.js').read_text()
    if case == 'browser':
        js = replace(js, '  const roots =', '  globalThis.keyTimes = [];\n  const roots =')
        js = replace(js, 'if (Object.keys(view).length) {',
                     'if (Object.keys(view).length) {\n        const begin = performance.now();')
        js = replace(js, 'pendingVersion = version;\n        flush();',
            '''pendingVersion = version;
        flush();
        globalThis.keyTimes.push(performance.now() - begin);''')
        js = replace(js, 'const reader = response.body.getReader();',
            '''const reader = response.body.getReader();
      globalThis.addEventListener('cut-live', () => reader.cancel().catch(() => {}), {once:true});''')
        if os.getenv('PROFILE') == '1':
            js, morph = profile(js, morph)
    elif case == 'faults':
        js = replace(js, '          render(text);', '          for (const frame of globalThis.intercept(text)) render(frame);')
    (tmp / 'lab-live.js').write_text(morph + '\n;\n' + js)
    edit(common / 'commons.erl', ('fun zev_live:assets/0', '''fun() ->
        {ok, JS} = file:read_file("lab-live.js"), #{~"zev-live.js" => JS} end'''))

def profile(js, morph):
    # Separate diagnostic run. Keep the ordinary browser timer free of probes.
    js = replace(js, '  globalThis.keyTimes = [];', '''  globalThis.keyTimes = [];
  globalThis.stages = [];
  const mark = () => globalThis.stages.at(-1).push(performance.now());''')
    js = replace(js, 'const begin = performance.now();',
                 'const begin = performance.now(); globalThis.stages.push([begin]);')
    for line in ['const active = document.activeElement;', 'const fragment = ',
                 'if (drafts.size) mergeDrafts(fragment.content);', 'ZevMorph.patch(content, fragment.content);',
                 "announce('patched', { version });", 'for (const saved of scroll) {',
                 'globalThis.keyTimes.push(performance.now() - begin);']:
        js = replace(js, line, 'mark(); ' + line)
    morph = replace(morph, '    const controls = [];',
                    '    globalThis.stages.at(-1).push(performance.now());\n    const controls = [];')
    morph = replace(morph, '    for (const [node, target] of controls) {',
                    '    globalThis.stages.at(-1).push(performance.now());\n    for (const [node, target] of controls) {')
    return js, morph

def workload(common):
    counters = """function totals(clients: Session[]) {
  const add = (key: 'frames'|'bytes'|'client_ms'|'keyed'|'parse_ms'|'full') =>
    clients.reduce((sum, c) => sum + c.counters()[key], 0);
  return {frames:add('frames'),bytes:add('bytes'),client_ms:add('client_ms'),
    keyed:add('keyed'),parse_ms:add('parse_ms'),full:add('full')};
}
"""
    stress = common / 'stress.ts'
    text = stress.read_text()
    # Use the original 65-reader workload, skipping unrelated load phases.
    text = text[:text.index('    for (const n of [32')] + text[text.index('    await cohort(65'):]
    stress.write_text(text)
    edit(stress,
        ('async function board(clients: Session[]) {', counters + 'async function board(clients: Session[], lab: Lab) {'),
        ("connect('/board', i > 0), board);", "connect('/board', i > 0), (clients) => board(clients, lab));"),
        ('const create = measure(clients);', "await lab.command('observe'); const create = measure(clients);"),
        ("...created });", "...created, ...totals(clients), metrics:await lab.command('metrics'), vm:await lab.command('status') });"),
        ('const finish = measure(clients);\n    const receipts = await Promise.all(editors',
         "await lab.command('observe'); const finish = measure(clients);\n    const receipts = await Promise.all(editors"),
        ('writes: winners, conflicts, ...result });', "writes: winners, conflicts, ...result, ...totals(clients), metrics:await lab.command('metrics'), vm:await lab.command('status') });"))
    edit(common / 'paced.ts',
        ('import { attr, cohort, connect }', 'import { attr, cohort, connect, type Session }'),
        ('const now =', counters + 'const now ='),
        ('const origin = now()', "await server.command('observe'); board.forEach(c=>c.reset()); const origin = now()"),
        ('for (const row of records)', """console.log(JSON.stringify({app:'summary',...totals(board),
          metrics:await server.command('metrics'),vm:await server.command('status')}));
        for (const row of records)"""))

with tempfile.TemporaryDirectory(prefix='zev-keys-') as directory:
    tmp = Path(directory)
    build(tmp)
    if case == 'contracts':
        driver = tmp / 'tools/browser'
        copy_files(root / 'tools/browser', driver, ['live_morph_test.ts', 'live_client_test.ts'])
        subprocess.run(['deno', 'test', '--config', 'deno.json', '--frozen', '-A', 'live_morph_test.ts', 'live_client_test.ts',
                        '../../experiments/collections/dom_test.ts'], cwd=driver, check=True)
    elif case == 'test':
        subprocess.run(['escript','experiments/commons/run','test'], cwd=tmp, check=True)
    else:
        folder = 'commons' if case in ('burst','paced','mixed') else 'collections'
        script = 'stress' if case == 'burst' else case
        subprocess.run(['deno','run','--config','deno.json','--frozen','-A',
                        f'../../experiments/{folder}/{script}.ts', *args], cwd=tmp/'tools/browser', check=True)
