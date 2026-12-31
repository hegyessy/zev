<h1>Edit @@NAME@@</h1>
<p>{{data.message}}</p>
<form method="post" action="{{data.action}}">
<input type="hidden" name="csrf" value="{{state.csrf}}">
<input type="hidden" name="revision" value="{{data.revision}}">
{{> @@NAME@@/fields}}
<button type="submit">Save</button>
</form>
<p><a href="{{data.action}}">Open the latest record</a></p>
<p><a href="{{data.collection_url}}">Back to records</a></p>
