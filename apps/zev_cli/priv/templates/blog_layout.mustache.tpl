<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="{{data.description}}">
  <title>{{data.title}}</title>
  {{{head}}}
</head>
<body>
  <header><a href="{{data.index_url}}">Journal</a> · <a href="/">@@APP@@</a></header>
  <main>
    <article>
      <p><time>{{data.date}}</time></p>
      {{{content}}}
    </article>
  </main>
</body>
</html>
