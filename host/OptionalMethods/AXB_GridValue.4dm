// Read one displayed scalar. Never serialize an application's object graph.
#DECLARE($state : Object; $column : Object; $row : Integer) -> $result : Object
var $pointer : Pointer
var $item; $request : Object
var $value; $cursor; $raw : Variant
var $issue; $part : Text
var $parts : Collection
var $type; $checked : Integer
$result:=New object("ok"; True; "value"; ""; "editable"; False; "enabled"; True)
If (($column.protected=True) | ($column.blank=True) | ($column.fallbackEmpty=True))
 return
End if
If ($column.controlRole="button")
 // A row button has no value of its own; it is pressed, not read.
 return New object("ok"; True; "role"; "button"; "value"; ""; "label"; $column.label; "enabled"; $column.enabled; "editable"; $column.editable=True)
End if
$issue:=String($row)+":"+$column.name
If ($state.valueIssues=Null)
 $state.valueIssues:=New object
End if
If ($column.value#Null)
 $request:=New object("row"; $row; "column"; $column.name)
 If ($state.binding.positionalKeys=True)
  $request.key:=$state.binding.keys[$row-1]
  If ($state.binding.source#Null)
   $request.item:=$state.binding.source[$row-1]
  End if
 Else
  If (Value type($column.pointer)=Is pointer)
   $pointer:=$state.binding.keyPointer
   $request.key:=$pointer->{$row}
  Else
   $raw:=AXB_GridRow($state; $row)
   If ($raw=Null)
    $state.valueIssues[$issue]:=$column.name
    $result.ok:=False
    $result.value:="Row is unavailable"
    return
   End if
   $request.item:=$raw
   $request.key:=$request.item[$state.binding.keyProperty]
  End if
 End if
 // Match the collection/entity renderer's This without evaluating its source.
 // Array callbacks keep a null receiver and use the current source row.
 $value:=$column.value.call($request.item; $request)
 If (Value type($value)=Is text)
  OB REMOVE($state.valueIssues; $issue)
  $result.value:=$value
 Else
  $state.valueIssues[$issue]:=$column.name
  $result.ok:=False
  $result.value:="Cell description required"
 End if
 return
End if
If (Value type($column.pointer)=Is pointer)
 $pointer:=$column.pointer
 $value:=$pointer->{$row}
Else
 // A source row that is not an object (a scalar, or a source the binding no longer
 // holds) is unavailable, not a retype error in front of the user.
 $item:=AXB_GridRow($state; $row)
 If (($item=Null) && ($column.property="value") && (Value type($state.binding.source)=Is collection) && ($row>=1) && ($row<=$state.binding.source.length))
  // A collection of scalars renders This.value, which is the element itself.
  $raw:=$state.binding.source[$row-1]
  If (Value type($raw)#Is object)
   $item:=New object("value"; $raw)
  End if
 End if
 If ($item=Null)
  $state.valueIssues[$issue]:=$column.name
  $result.ok:=False
  $result.value:="Row is unavailable"
  return
 End if
 If (Position("."; $column.property)>0)
  $parts:=Split string($column.property; ".")
  $cursor:=$item
  For each ($part; $parts)
   If (($cursor=Null) || (Value type($cursor)#Is object))
    $cursor:=Null
    break
   End if
   $cursor:=$cursor[$part]
  End for each
  $value:=$cursor
 Else
  $value:=$item[$column.property]
 End if
 // List fields retain their native type even when objects store dates as
 // strings or times as numbers. ORDA always expresses time in seconds;
 // native snapshots follow the application's object compatibility setting.
 If (($column.fieldType#Null) & ($value#Null) & (Position("."; $column.property)=0))
  If ($column.fieldType=Is time)
   If (Value type($state.binding.source)=Is collection)
    $value:=OB Get($item; $column.property; Is time)
   Else
    $value:=Time($value)
   End if
  End if
  If (($column.fieldType=Is date) & (Value type($state.binding.source)=Is collection))
   $value:=OB Get($item; $column.property; Is date)
  End if
 End if
 If (($state.liveValues#Null) && ($state.binding.records#Null) && ($state.liveValues.record=$state.binding.records[$row-1]) && OB Is defined($state.liveValues.values; $column.name))
  $value:=$state.liveValues.values[$column.name]
  If (New collection(Is date; Is time).indexOf($column.fieldType)>=0)
   $value:=OB Get($state.liveValues.values; $column.name; $column.fieldType)
  End if
 End if
End if
If (($column.styled=True) & (Value type($value)=Is text))
 $value:=ST Get plain text($value)
End if
If (($value=Null) || (New collection(Is text; Is real; Is integer; Is longint; Is date; Is time; Is Boolean).indexOf(Value type($value))>=0))
 OB REMOVE($state.valueIssues; $issue)
 $type:=Value type($value)
 $result.value:=AXB_ControlValue($value; $column.format)
 // Null collection/entity expressions cannot enter a native cell editor.
 $result.editable:=($value#Null) & ($column.styled#True) & (Position("."; $column.property)=0)
 If (($column.controlRole="checkbox") & ($type#Is Boolean))
  If ((New collection(Is real; Is integer; Is longint).indexOf($type)<0) || ($value=Null) || ($column.threeStates & (New collection(0; 1; 2).indexOf($value)<0)))
   $result.ok:=False
   $result.editable:=False
   $state.valueIssues[$issue]:=$column.name
   return
  End if
  $checked:=Choose($value=0; 0; 1)
  If ($column.threeStates)
   $checked:=$value
  End if
  $result.role:="checkbox"
  $result.checked:=$checked
  $result.value:=String($checked)
  return
 End if
 If (($type=Is Boolean) & ($column.controlRole#"text"))
  $result.boolean:=True
  If (($column.display=lk numeric format) & (Position(";"; $column.format)>0))
   $result.role:="popup"
  Else
   $result.role:="checkbox"
   $result.checked:=Choose($value; 1; 0)
   $result.label:=$column.format
   $result.value:=String($value)
  End if
 Else
  If (($column.display=lk three states checkbox) & ($value#Null))
   If (New collection(Is real; Is integer; Is longint).indexOf($type)<0)
    $result.ok:=False
    $result.editable:=False
    $state.valueIssues[$issue]:=$column.name
    return
   End if
   $result.editable:=$value>=0
   $result.enabled:=$value>=0
   If ($value=-1)
    $result.value:=""
   Else
    If (($value<0) & (New collection(-2; -3; -4).indexOf($value)<0))
     $result.ok:=False
     $result.value:="Unsupported checkbox state"
     $state.valueIssues[$issue]:=$column.name
     return
    End if
    $checked:=2
    If (($value=0) | ($value=-2))
     $checked:=0
    End if
    If (($value=1) | ($value=-3))
     $checked:=1
    End if
    $result.role:="checkbox"
    $result.checked:=$checked
    // A numeric format is not the checkbox caption. Its column label names
    // the control; applications can supply a missing caption in that label.
    $result.value:=String($checked)
   End if
  End if
 End if
Else
 $state.valueIssues[$issue]:=$column.name
 $result.ok:=False
 $result.value:="Cell description required"
End if
