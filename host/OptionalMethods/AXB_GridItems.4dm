// The objects at each position of a collection list box, as last published when none moved.
// A sort in place keeps the collection and moves its objects. Comparing a bounded sample of
// positions, spread over the list, notices that at a cost independent of the list's length;
// a reorder the sample misses still shows its new values once the cached pages expire, half a
// second later. A new copy is made only when a sampled object moved, or the count changed.
#DECLARE($state : Object; $source : Collection) -> $items : Collection
var $row; $step : Integer
$items:=$state.positionItems
If (($items#Null) && ($items.length=$source.length))
 $step:=New collection(1; Int($source.length/128)).max()
 For ($row; 0; $source.length-1; $step)
  If ($items.indexOf($source[$row]; $row)#$row)
   $items:=Null
   break
  End if
 End for
 If (($items#Null) && ($source.length>0))
  If ($items.indexOf($source[$source.length-1]; $source.length-1)#($source.length-1))
   $items:=Null
  End if
 End if
 If ($items#Null)
  return
 End if
End if
$items:=$source.slice(0)
$state.positionItems:=$items
