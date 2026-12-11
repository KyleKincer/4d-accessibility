// The object at a 1-based row of a grid's collection or entity selection source,
// or Null when the binding holds no source, the row is out of range, or the
// element is not an object. Never assign an unchecked element to an Object.
#DECLARE($state : Object; $row : Integer) -> $item : Object
var $source; $value : Variant
If (($state=Null) || ($state.binding=Null))
 return
End if
$source:=$state.binding.source
If (Value type($source)=Is collection)
 If (($row<1) || ($row>$source.length))
  return
 End if
 $value:=$source[$row-1]
 If (Value type($value)=Is object)
  $item:=$value
 End if
 return
End if
If ((Value type($source)=Is object) && OB Instance of($source; 4D.EntitySelection))
 If (($row<1) || ($row>$source.length))
  return
 End if
 $item:=$source[$row-1]
End if
