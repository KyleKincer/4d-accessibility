// The objects at each position of a collection list box, as last published when none moved.
// A sort in place keeps the collection and moves its objects, which must retire the grid's
// generation. Comparing in place costs one native search per row, found at once when nothing
// moved, and allocates nothing; a new copy is made only when an object moved or the count changed.
#DECLARE($state : Object; $source : Collection) -> $items : Collection
var $row : Integer
$items:=$state.positionItems
If (($items#Null) && ($items.length=$source.length))
 For ($row; 0; $source.length-1)
  If ($items.indexOf($source[$row]; $row)#$row)
   $items:=Null
   break
  End if
 End for
 If ($items#Null)
  return
 End if
End if
$items:=$source.slice(0)
$state.positionItems:=$items
