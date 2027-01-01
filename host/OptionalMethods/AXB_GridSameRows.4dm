// Whether the rows an action is meant for still hold what was last published for them, where a
// row's key is only its place. Reads those rows alone, from the list's own source: no value or
// other application Formula runs, and no related or computed attribute is evaluated.
#DECLARE($state : Object; $expected : Object) -> $same : Boolean
var $key; $id; $text : Text
var $given; $column; $value; $dataClass; $item : Object
var $own : Collection
var $attribute : Text
var $compared; $equal : Integer
$same:=True
If (($expected=Null) | Not($state.binding.positionalKeys=True))
 return
End if
$dataClass:=$state.binding.dataClass
For each ($key; $expected)
 If (Not(OB Is defined($state.positions; $key)))
  return False
 End if
 $own:=Null
 If (Value type($state.binding.source)=Is collection)
  // An object of a class can work out a property in its own code: only what it holds is read.
  $item:=AXB_GridRow($state; $state.positions[$key])
  $dataClass:=Null
  If ($item#Null)
   If (OB Instance of($item; 4D.Entity))
    $dataClass:=$item.getDataClass()
   Else
    $own:=OB Keys($item)
   End if
  End if
 End if
 $compared:=0
 $equal:=0
 For each ($id; $expected[$key].cells)
  $column:=$state.columns[$id]
  If (($column=Null) || ($column.value#Null) || ($column.protected=True) || (($expected[$key].edited#Null) && ($expected[$key].edited.indexOf($id)>=0)))
   continue
  End if
  $attribute:=String($column.property)
  If (($own#Null) && ($attribute#"value") && (AXB_KeyIndex($own; Split string($attribute; ".")[0])<0))
   continue
  End if
  If (($dataClass#Null) && ((Position("."; String($column.property))>0) || ($dataClass[String($column.property)]=Null) || ($dataClass[String($column.property)].kind#"storage")))
   continue
  End if
  $given:=$expected[$key].cells[$id]
  $value:=AXB_GridValue($state; $column; $state.positions[$key])
  $text:=String($value.value)
  If (Length($given.value)>=999)
   $text:=Substring($text; 1; Length($given.value))
  End if
  $compared:=$compared+1
  If ((Compare strings($text; $given.value; sk char codes)=0) & (($given.checked=Null) | ($value.checked=$given.checked)))
   $equal:=$equal+1
  End if
 End for each
 // The application can work out the other cells of a row just edited: one the same is enough.
 If (($compared>0) & ($equal<Choose($expected[$key].edited=Null; $compared; 1)))
  return False
 End if
End for each
