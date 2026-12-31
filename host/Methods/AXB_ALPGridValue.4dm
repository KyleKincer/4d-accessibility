// Read the vendor's displayed cell and permissions, including an uncommitted
// checkbox editor. Bound array pointers stay in the owning host form.
#DECLARE($state : Object; $column : Object; $row : Integer) -> $result : Object
var $area; $mode; $error; $checked : Integer
var $hidden; $protected; $boolean : Boolean
var $source : Pointer
var $semantic : Variant
var $text : Text
$area:=$state.area
$hidden:=AL_GetCellLongProperty($area; $row; $column.number; ALP_Cell_Invisible)#0
$protected:=AXB_ALPProtected($area; $row; $column.number)
$mode:=AL_GetCellLongProperty($area; $row; $column.number; ALP_Cell_Enterable)
If ($mode=-1)
 $mode:=AL_GetColumnLongProperty($area; $column.number; ALP_Column_Enterable)
End if
$result:=New object("ok"; True; "value"; ""; "enabled"; Not($hidden); "editable"; ($column.typed | $column.checkbox) & Not($hidden | $protected) & ((AL_GetAreaLongProperty($area; ALP_Area_ReadOnly)%2)=0) & ($column.field#True) & (New collection(1; 3; 5).indexOf($mode)>=0); "active"; False)
If ($protected)
 $result.protected:=True
End if
If ($hidden | $protected | ($column.fallbackEmpty=True))
 return
End if
If (($column.field=True) && (($row<$state.firstRow) | ($row>$state.lastRow)))
 // AreaList holds only the records on screen: reading another would load it.
 $result.unread:=True
 $result.editable:=False
 return
End if
If ($column.calculated=True)
 If ($column.shownCheckbox=True)
  $error:=AL_GetCellPtrProperty($area; $row; $column.number; ALP_Cell_Value; ->$boolean)
  If ($error#0)
   $state.unsettled:=($state.unsettled=True) | (($row>=Num($state.firstRow)) & ($row<=Num($state.lastRow)))
  Else
   $result.role:="checkbox"
   $result.checked:=Num($boolean)
   $result.value:=String($result.checked)
   $result.editable:=False
  End if
  return
 End if
 // Off screen, a calculated cell can have no value yet. This getter reports that as an error,
 // where the text getter opens the debugger of an interpreted project.
 $error:=AL_GetCellPtrProperty($area; $row; $column.number; ALP_Cell_FormattedValue; ->$text)
 If ($error#0)
  // $text can be undefined now. Just after a sort or scroll AreaList has not fetched a row on
  // screen yet: the next description asks for these values again.
  $state.unsettled:=($state.unsettled=True) | (($row>=Num($state.firstRow)) & ($row<=Num($state.lastRow)))
  return
 End if
 $result.value:=$text
 If ((AL_GetColumnLongProperty($area; $column.number; ALP_Column_Attributed)#0))
  $result.value:=AL_GetPlainText($text)
 End if
 return
End if
If ($column.value#Null)
 $semantic:=$column.value.call(Null; New object("key"; $state.rowKeys[$row-1]; "row"; $row; "column"; $column.number))
 If (Value type($semantic)#Is text)
  return New object("ok"; False)
 End if
 $result.value:=$semantic
Else
 If ($column.checkbox)
  $source:=$column.source
  If (Is nil pointer($source))
   return New object("ok"; False)
  End if
  If (($row<1) | ($row>Size of array($source->)))
   return New object("ok"; False)
  End if
  $checked:=Num($source->{$row})
  If ((AL_GetAreaLongProperty($area; ALP_Area_Selected)=1) & (AL_GetAreaLongProperty($area; ALP_Area_EntryInProgress)=1))
   If ((AL_GetAreaLongProperty($area; ALP_Area_EntryRow)=$row) & (AL_GetAreaLongProperty($area; ALP_Area_EntryColumn)=$column.number))
    If (Type($source->)=Boolean array)
     $error:=AL_GetAreaPtrProperty($area; ALP_Area_EntryValue; ->$boolean)
     $checked:=Num($boolean)
    Else
     $error:=AL_GetAreaPtrProperty($area; ALP_Area_EntryValue; ->$checked)
    End if
    If ($error#0)
     return New object("ok"; False)
    End if
    $result.active:=True
   End if
  End if
  If (($checked<0) | ($checked>2))
   return New object("ok"; False)
  End if
  $result.role:="checkbox"
  $result.checked:=$checked
  $result.focusable:=$column.focusable
  $result.value:=String($checked)
 Else
  $result.value:=AL_GetCellTextProperty($area; $row; $column.number; ALP_Cell_FormattedValue)
  If (AL_GetColumnLongProperty($area; $column.number; ALP_Column_Attributed)#0)
   $result.value:=AL_GetPlainText($result.value)
  End if
 End if
End if
