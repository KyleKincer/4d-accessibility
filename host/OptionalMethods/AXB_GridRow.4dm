// The object at a 1-based row of a grid's collection or entity selection source,
// or Null when the binding holds no source, the row is out of range, or the
// element is not an object. Never assign an unchecked element to an Object.
#DECLARE($state : Object; $row : Integer) -> $item : Object
var $source; $value : Variant
If (($state=Null) || ($state.binding=Null))
 return
End if
$source:=$state.binding.source
// A collection, or an entity selection (an object with a length, read by index).
If ((Value type($source)#Is collection) && ((Value type($source)#Is object) || (New collection(Is real; Is longint; Is integer).indexOf(Value type($source.length))<0)))
 return
End if
If (($row<1) || ($row>$source.length))
 return
End if
$value:=$source[$row-1]
If (Value type($value)=Is object)
 $item:=$value
End if
