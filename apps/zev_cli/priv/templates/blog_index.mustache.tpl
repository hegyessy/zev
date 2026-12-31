<section aria-labelledby="journal-title">
  <h1 id="journal-title">{{data.title}}</h1>
  <p>Stories, observations, and things worth sharing.</p>
  {{#data.posts}}
  <article>
    <h2><a href="{{url}}">{{title}}</a></h2>
    <p><time>{{date}}</time></p>
    <p>{{description}}</p>
  </article>
  {{/data.posts}}
  {{^data.posts}}<p>No published posts yet.</p>{{/data.posts}}
  {{#data.has_more}}<p>Showing the latest posts.</p>{{/data.has_more}}
</section>
