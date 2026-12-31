<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{{data.title}}@@TITLE_FALLBACK@@</title>
  {{#assets.prefix}}<link rel="stylesheet" href="{{#asset}}site.css{{/asset}}">{{/assets.prefix}}
  {{{head}}}
</head>
<body>
  <header><a href="/">@@APP@@</a></header>
  <main>{{{content}}}</main>
</body>
</html>
