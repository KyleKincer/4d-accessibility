// Whether the rows an action is meant for still hold what was last published for them, where a
// row's key is only its place. AreaList's getters supply them: no calculated column's method or
// value Formula runs. A cell AreaList holds no value for now, as a record off screen, is not
// compared: reading it would load the record.
#DECLARE($state : Object; $expected : Object) -> $same : Boolean
var $key; $id; $text : Text
var $given; $column; $value : Object
var $compared; $equal; $row; $error : Integer
$same:=True
If ($expected=Null)
 return
End if
For each ($key; $expected)
 If (Not(OB Is defined($state.positions; $key)))
  return False
 End if
 $row:=$state.positions[$key]
 $compared:=0
 $equal:=0
 For each ($id; $expected[$key].cells)
  $column:=$state.columns[$id]
  If (($column=Null) || ($column.value#Null) || (($expected[$key].edited#Null) && ($expected[$key].edited.indexOf($id)>=0)))
   continue
  End if
  If ($column.calculated=True)
   If (($column.field=True) && (($row<Num($state.firstRow)) | ($row>Num($state.lastRow))))
    continue
   End if
   $error:=AL_GetCellPtrProperty($state.area; $row; $column.number; ALP_Cell_FormattedValue; ->$text)
   If ($error#0)
    continue
   End if
  End if
  $value:=AXB_ALPGridValue($state; $column; $row)
  If (($value.protected=True) | ($value.unread=True))
   continue
  End if
  $given:=$expected[$key].cells[$id]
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
