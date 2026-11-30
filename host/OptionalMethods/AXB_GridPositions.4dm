// Positional row keys "1" to "count", built once per grid and count and shared by every
// description after: a large list box is described on every scroll. Callers only read them.
// With $index, the object mapping each key to its position instead.
#DECLARE($state : Object; $kind : Text; $count : Integer; $index : Boolean) -> $keys : Variant
var $row : Integer
var $cache : Object
If ($state.positionCache=Null)
 $state.positionCache:=New object
End if
$cache:=$state.positionCache[$kind]
If (($cache#Null) && ($cache.count=$count))
 return $cache.value
End if
If ($index)
 $keys:=New object
 For ($row; 1; $count)
  $keys[String($row)]:=$row
 End for
Else
 $keys:=New collection
 For ($row; 1; $count)
  $keys.push(String($row))
 End for
End If
$state.positionCache[$kind]:=New object("count"; $count; "value"; $keys)
