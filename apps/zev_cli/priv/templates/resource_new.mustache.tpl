<h1>Create @@NAME@@</h1>
<p>{{data.message}}</p>
<form method="post" action="{{data.action}}">
<input type="hidden" name="csrf" value="{{state.csrf}}">
{{> @@NAME@@/fields}}
<button type="submit">Create</button>
</form>
<p><a href="{{data.collection_url}}">Back to records</a></p>
