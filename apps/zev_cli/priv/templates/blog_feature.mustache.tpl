<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="{{data.description}}">
  <title>{{data.title}}</title>
  {{{head}}}
</head>
<body class="field-notes">
  <header class="field-notes-nav"><a href="{{data.index_url}}">Journal</a><span>@@APP@@ / Field notes</span></header>
  <main class="field-notes-story">
    <aside class="field-notes-art" aria-hidden="true"><span>Look<br>closer.</span></aside>
    <article>
      <p class="field-notes-date"><time>{{data.date}}</time> / A notebook from outside</p>
      {{{content}}}
    </article>
  </main>
</body>
</html>
