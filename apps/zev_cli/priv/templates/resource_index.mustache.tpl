<h1>@@NAME@@ records</h1>
<p><a href="{{data.new_url}}">Create a record</a></p>
@@SEARCH_FORM@@
<ul>
{{#data.members}}<li><a href="{{url}}">{{label}}</a></li>{{/data.members}}
{{^data.members}}<li>No records yet.</li>{{/data.members}}
</ul>
{{#data.next}}<a href="{{data.next}}">Next</a>{{/data.next}}
