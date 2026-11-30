// Serve queued grid page requests in their original form view, grouped by grid: one read per
// grid reads all of that grid's queued pages against one fresh description. Each cycle stops
// once it has spent its time budget, so a client reading a whole large grid never holds the
// form's process for long; what is left is served on the next cycles.
#DECLARE($context : Object; $tree : Object; $requests : Collection)
var $query; $route; $packet; $reply; $token; $entry : Object
var $key; $node : Text
var $queries; $remaining : Collection
var $started; $room : Integer
If ($context.gridQueue=Null)
 $context.gridQueue:=New collection
 $context.gridQueued:=New object
End if
If ($requests#Null)
 For each ($query; $requests)
  $key:=Generate digest(JSON Stringify($query); SHA256 digest)
  If (Not(OB Is defined($context.gridQueued; $key)) & ($context.gridQueue.length<256))
   $context.gridQueued[$key]:=True
   $context.gridQueue.push(New object("key"; $key; "query"; $query))
  End if
 End for each
End if
$context.gridPages:=New collection
$started:=Milliseconds
// Budget per cycle, in milliseconds. One grid is always served, however long it takes.
While (($context.gridQueue.length>0) & ((Milliseconds-$started)<12))
 // The plugin takes at most 32 pages in one exchange, across all grids: keep the rest queued.
 $room:=32-$context.gridPages.length
 If ($room<=0)
  break
 End if
 $node:=$context.gridQueue[0].query.node
 $queries:=New collection
 $remaining:=New collection
 For each ($entry; $context.gridQueue)
  If ((Compare strings($entry.query.node; $node; sk char codes)=0) & ($queries.length<$room))
   $queries.push($entry.query)
   OB REMOVE($context.gridQueued; $entry.key)
  Else
   $remaining.push($entry)
  End if
 End for each
 $context.gridQueue:=$remaining
 $route:=$tree.routes[$node]
 If (($route#Null) && ($route.node.grid#Null) && $route.node.visible)
  $packet:=New object("operation"; "readGrid"; "rootView"; $context.view; "path"; $route.path; "lineage"; $route.lineage; "instance"; $route.instance; "scope"; $route.scope; "action"; New object("node"; $route.localID); "requests"; $queries; "depth"; 0; "fresh"; $context.fresh=True)
  $reply:=AXB_View($packet)
  If (($reply.ok=True) && ($reply.pages#Null))
   $context.gridPages:=$context.gridPages.concat($reply.pages)
  End if
 End if
End while
$token:=$context.token
Use ($token)
 // Background cache requests must not keep full-form discovery in the fast
 // editor loop. They continue on the ordinary bounded polling schedule.
 $token.fast:=($context.pending#Null)
 // Pages left for the next cycles ask for that cycle promptly.
 // So do pages read now: they reach the plugin with the next exchange, which an unchanged form
 // would otherwise not have until a client asked again, seconds later.
 $token.again:=(AXB_FormRoots[String(Current form window)].describeAgain=True) | ($context.gridQueue.length>0) | ($context.gridPages.length>0)
End use
