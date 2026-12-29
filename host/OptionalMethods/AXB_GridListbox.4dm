// Full logical listbox provider. Host pointers never enter JSON or the
// compiled component. Expensive values are read only for requested pages.
#DECLARE($operation : Text; $options : Object; $state : Object; $request : Object) -> $result : Object
var $node; $reply; $column; $columnsByID; $positions; $known; $frames; $headers; $rowFrames; $descriptor; $header; $page; $rowData; $cell; $item; $action; $binding; $attribute; $metadata; $capture; $outline : Object
var $rows; $columns; $selected; $disabled; $unselectable; $uneditable; $visible; $allKeys; $clip; $frame; $pageRows; $cells; $actual; $rowLayout; $columnLayout; $topology; $visibleKeys : Collection
var $keys; $selection; $control; $pointer; $previous; $headerPointer : Pointer
var $name; $key; $columnID; $columnName; $orderState; $text; $expression; $property; $variableName : Text
var $count; $row; $i; $c; $first; $scrollColumn; $flags; $left; $top; $right; $bottom; $bodyTop; $lockedRight; $locked; $headerHeight; $sortValue; $tableNumber; $fieldNumber; $position; $frameCount; $coordinateOffset; $rowLimit : Integer
var $hierarchical; $enabled; $rebound; $singleClick; $sortable; $headerClick; $array; $grouped; $fallbackEmpty; $styledColumn; $positionalRows; $rowDisabled : Boolean
var $rowFlags : Collection
var $rowGeometry : Object
var $selectionMode : Integer
$result:=New object("ok"; False; "error"; "unsupportedLogicalListbox"; "status"; "rejected"; "message"; "Grid is unavailable"; "nodes"; New collection; "pages"; New collection)
$name:=$options.objectName
$grouped:=$options.kind="outline"
$array:=New collection("array"; "outline").indexOf($options.kind)>=0
If ($operation#"describe")
 return AXB_GridListboxAction($operation; $options; $state; $request)
End if
$state.valid:=False
$state.editingIssues:=New collection
If ($grouped)
 // Keep the actual Formula reference. Replacing or removing application
 // authority must retire requests queued against the earlier controller.
 If (($state.disclosureConfigured=True) && (New collection($options.setExpanded).indexOf($state.setExpanded)#0))
  $state.generation:=Generate UUID
  $state.outlinePrevious:=Null
  $state.valueIssues:=New object
 End if
 $state.disclosureConfigured:=True
 $state.setExpanded:=$options.setExpanded
End if
ARRAY TEXT($parts; 0)
ARRAY LONGINT($headerEvents; 0)
ARRAY LONGINT($columnEvents; 0)
$reply:=AXB_Host("node"; New object("objectName"; $name; "id"; $options.id; "role"; "table"; "label"; $options.label; "value"; ""; "enabled"; True))
If (Not($reply.ok=True))
 return $reply
End if
$node:=$reply.node
$node.objectName:=$name
$result.ok:=True
$result.nodes.push($node)
$node.enabled:=False
If ($options.meta#Null)
 If (Not(OB Is defined($state; "metaExpression")))
  $state.metaExpression:=LISTBOX Get property(*; $name; lk meta expression)
 End if
 If (Compare strings(LISTBOX Get property(*; $name; lk meta expression); $state.metaExpression; sk char codes)#0)
  $node.label:=$options.label+": row metadata expression changed; restart with its matching Formula"
  return
 End if
End if
$binding:=AXB_GridBinding($options; $state)
If (Not($binding.ok))
 If ($binding.loading=True)
  $state.suspended:=True
  $node.label:=$options.label+": loading"
 Else
  $node.label:=$options.label+": "+$binding.message
 End if
 return
End if
$count:=$binding.count
$keys:=Null
$selection:=Null
$control:=Null
If ($array)
 If (Value type($binding.keyPointer)=Is pointer)
  $keys:=$binding.keyPointer
 End if
 $selection:=$binding.selectionPointer
 $control:=$binding.controlPointer
End if
$coordinateOffset:=Choose($grouped; $binding.coordinateOffset; 0)
LISTBOX GET OBJECTS(*; $name; $parts)
If ($grouped)
 If ((Size of array($parts)<3) || Not(OBJECT Get visible(*; $parts{1})))
  $node.label:=$options.label+": first hierarchy column must remain visible"
  return
 End if
 If (($options.columns#Null) && ($options.columns[$parts{1}]#Null))
  $metadata:=$options.columns[$parts{1}]
  If (($metadata.decorative=True) | ($metadata.value#Null))
   $node.label:=$options.label+": first hierarchy column must retain its native labels"
   return
  End if
 End if
End if
$sortable:=LISTBOX Get property(*; $name; lk sortable)=lk yes
OBJECT GET EVENTS(*; $name; $headerEvents)
$headerClick:=Find in array($headerEvents; On Header Click)>0
If ($options.columns#Null)
 For each ($columnName; $options.columns)
  $i:=0
  For ($c; 1; Size of array($parts); 3)
   If (Compare strings($parts{$c}; $columnName; sk char codes)=0)
    $i:=$c
    break
   End if
  End for
  If ($i=0)
   $node.label:=$options.label+": unknown column description "+$columnName
   return
  End if
 End for each
End if
If ($array && Not($binding.positionalKeys=True) && (Find in array($parts; $options.keyColumn)<1))
 return
End if
$columns:=New collection
$columnLayout:=New collection
$columnsByID:=New object
For ($i; 1; Size of array($parts); 3)
 $columnName:=$parts{$i}
 If (OBJECT Get visible(*; $columnName))
  $metadata:=New object
  If (($options.columns#Null) && ($options.columns[$columnName]#Null))
   $metadata:=$options.columns[$columnName]
  End if
  If ((($metadata.decorative=True) | ($metadata.value#Null)) & OBJECT Get enterable(*; $columnName))
   $state.editingIssues.push($columnName)
  End if
  // Omitted columns keep their actual layout width in 4D.
  If ($metadata.decorative=True)
   continue
  End if
  $pointer:=Null
  $property:=""
  $expression:=""
  $fallbackEmpty:=False
  $styledColumn:=False
  $enabled:=OBJECT Get enterable(*; $columnName) & (OBJECT Get font(*; $columnName)#"%password")
  If ($array)
   $pointer:=OBJECT Get pointer(Object named; $columnName)
   If ($grouped & ($i=1))
    // The last hierarchy pointer binds ordinary first-column leaves.
    $pointer:=$binding.hierarchy[$binding.hierarchy.length-1]
   End if
   If (Is nil pointer($pointer))
    If (($options.auto=True) | ($options.positionalKeys=True))
     $fallbackEmpty:=True
     $enabled:=False
    Else
     $node.label:=$options.label+": "+$columnName+" has no array binding"
     return
    End if
   Else
    If (New collection(Text array; Real array; Integer array; LongInt array; Boolean array; Date array; Time array).indexOf(Type($pointer->))<0)
     If ($metadata.value=Null)
      If ((($options.auto=True) | ($options.positionalKeys=True)) & (New collection(Picture array; Object array; Pointer array).indexOf(Type($pointer->))>=0))
       $fallbackEmpty:=True
       $enabled:=False
      Else
       $node.label:=$options.label+": "+$columnName+" needs a displayed-value description"
       return
      End if
     Else
      If (New collection(Picture array; Object array).indexOf(Type($pointer->))<0)
       $node.label:=$options.label+": "+$columnName+" has an unsupported array binding"
       return
      End if
     End if
    End if
    If (Not($fallbackEmpty) & (Size of array($pointer->)#$count))
     If (($options.auto=True) | ($options.positionalKeys=True))
      $state.suspended:=True
      $node.label:=$options.label+": loading"
      return
     End if
     $node.label:=$options.label+": "+$columnName+" has a different row count"
     return
    End if
   End if
  Else
   $expression:=LISTBOX Get column formula(*; $columnName)
   If ($metadata.value=Null)
    If ($options.kind="selection")
     $pointer:=OBJECT Get pointer(Object named; $columnName)
     $property:=""
     If (Not(Is nil pointer($pointer)))
      RESOLVE POINTER($pointer; $variableName; $tableNumber; $fieldNumber)
      If (($tableNumber=$binding.table) & ($fieldNumber>0))
       $property:=Field name($tableNumber; $fieldNumber)
      End if
     End if
     If ($property="")
      If (($options.auto=True) | ($options.positionalKeys=True))
       $fallbackEmpty:=True
       $enabled:=False
      Else
       $node.label:=$options.label+": "+$columnName+" needs a displayed-value description"
       return
      End if
     End if
    Else
     If (Position("This:C1470."; $expression)=1)
      $expression:="This."+Substring($expression; 12)
     End if
     If (Not(Match regex("^This([.][[:alpha:]_][[:alnum:]_]*)+$"; $expression)))
      If (($options.auto=True) | ($options.positionalKeys=True))
       $fallbackEmpty:=True
       $enabled:=False
      Else
       $node.label:=$options.label+": "+$columnName+" needs a displayed-value description"
       return
      End if
     Else
      $property:=Substring($expression; 6)
     End if
    End if
    If (Not($fallbackEmpty) & (($options.kind="entity") | ($options.kind="selection")))
     If ($binding.dataClass#Null)
      If (Position("."; $property)>0)
       $enabled:=False
      Else
       $attribute:=$binding.dataClass[$property]
       If (($attribute=Null) || ($attribute.kind#"storage") || (New collection("string"; "number"; "date"; "bool").indexOf($attribute.type)<0))
        If (($options.auto=True) | ($options.positionalKeys=True))
         $fallbackEmpty:=True
         $enabled:=False
        Else
         $node.label:=$options.label+": "+$columnName+" needs a displayed-value description"
         return
        End if
       Else
        $enabled:=$enabled & Not($attribute.readOnly=True)
       End if
      End if
     Else
      $enabled:=False
     End if
    End if
   End if
  End if
  If ((LISTBOX Get property(*; $columnName; lk multi style)=1) & ($metadata.value=Null))
   If (($options.auto=True) | ($options.positionalKeys=True))
    $styledColumn:=True
    $enabled:=False
   Else
    $node.label:=$options.label+": "+$columnName+" needs a styled-value description"
    return
   End if
  End if
  $enabled:=$enabled & ($metadata.value=Null) & Not($grouped) & Not($fallbackEmpty) & Not($styledColumn) & (Position("."; $property)=0)
  $columnID:=$columnName
  $text:=OBJECT Get title(*; $parts{$i+1})
  If ($text="")
   $text:=$columnName
  End if
  If ($metadata.label#Null)
   $text:=$metadata.label
  End if
  OBJECT GET EVENTS(*; $columnName; $columnEvents)
  $sortValue:=0
  $headerPointer:=OBJECT Get pointer(Object named; $parts{$i+1})
  If (Not(Is nil pointer($headerPointer)))
   If (New collection(Is real; Is longint).indexOf(Value type($headerPointer->))>=0)
    $sortValue:=$headerPointer->
   End if
  End if
  $header:=New object("visible"; LISTBOX Get property(*; $name; lk display header)=lk yes; "enabled"; OBJECT Get enabled(*; $parts{$i+1}); "press"; $sortable | $headerClick | (Find in array($columnEvents; On Header Click)>0); "sortable"; $sortable | ($sortValue>0); "sort"; "none")
  If ($grouped)
   $header.press:=False
  End if
  Case of
   : ($sortValue=1)
    $header.sort:="ascending"
   : ($sortValue=2)
    $header.sort:="descending"
  End case
  $columns.push(New object("id"; $columnID; "label"; $text; "enabled"; OBJECT Get enabled(*; $columnName); "editable"; $enabled; "header"; $header))
  $columns[$columns.length-1].automationKey:=Choose($metadata.automationKey=Null; $columnName; $metadata.automationKey)
  $column:=New object("name"; $columnName; "number"; Int(($i-1)/3)+1; "property"; $property; "format"; OBJECT Get format(*; $columnName); "protected"; OBJECT Get font(*; $columnName)="%password")
  $column.coordinateNumber:=$column.number+$coordinateOffset
  $column.blank:=$grouped && ($i=1) && ($binding.hierarchy.length=1)
  $column.headerName:=$parts{$i+1}
  $column.header:=$header
  $column.display:=LISTBOX Get property(*; $columnName; lk display type)
  $column.value:=$metadata.value
  $column.expression:=$expression
  $column.editable:=$enabled
  $column.fallbackEmpty:=$fallbackEmpty
  $column.styled:=$styledColumn
  If ($array & Not($fallbackEmpty))
   $column.pointer:=$pointer
  End if
  $columnsByID[$columnID]:=$column
  If ($count>0)
   LISTBOX GET CELL COORDINATES(*; $name; $column.coordinateNumber; 1; $left; $top; $right; $bottom)
  Else
   OBJECT GET COORDINATES(*; $columnName; $left; $top; $right; $bottom)
  End if
  $columnLayout.push(New collection($left; $right-$left))
 End if
End for
$rows:=New collection
$rowLayout:=New collection
$selected:=New collection
$disabled:=New collection
$unselectable:=New collection
$uneditable:=New collection
$selectionMode:=LISTBOX Get property(*; $name; lk selection mode)
$singleClick:=LISTBOX Get property(*; $name; lk single click edit)=lk yes
$positions:=New object
$known:=New object
$allKeys:=$binding.keys
If (Not($grouped))
 // Positional keys are generated unique. Every per-row step below is plain arithmetic:
 // a large list box is described on every scroll, so no 4D command or allocation runs per row.
 $positionalRows:=$binding.positionalKeys=True
 $rowFlags:=$binding.rowFlags
 $rowLimit:=$count
 If ($positionalRows & Is nil pointer($control) & ($rowFlags=Null))
  // Every row shown, keyed "1" to count, none disabled: the rows and their positions are the
  // cached keys, and only the selected rows need visiting.
  $rows:=$allKeys
  $positions:=AXB_GridPositions($state; "index:"+$options.kind; $count; True)
  $row:=$binding.selected.indexOf(True)
  While ($row>=0)
   $selected.push($allKeys[$row])
   $row:=$binding.selected.indexOf(True; $row+1)
  End while
  $rowLimit:=0
 Else
  $rowLimit:=$count
 End if
 For ($row; 1; $rowLimit)
  $key:=$allKeys[$row-1]
  If (Not($positionalRows))
   If (($key="") | (Length($key)>256) | OB Is defined($known; $key))
    $node.label:=$options.label+": row keys must be unique nonempty text"
    return
   End if
   $known[$key]:=True
  End if
  $flags:=0
  If (Not(Is nil pointer($control)))
   If (Type($control->)=Boolean array)
    // Legacy hidden-row arrays use True for hidden, False for visible.
    $flags:=Num($control->{$row})
   Else
    $flags:=$control->{$row}
   End if
  Else
   If ($rowFlags#Null)
    $flags:=$rowFlags[$row-1]
   End if
  End if
  If (($flags<0) | ($flags>7))
   return
  End if
  // Odd flags hide the row.
  If (($flags%2)=0)
   $rows.push($key)
   $positions[$key]:=$row
   If ($binding.selected[$row-1])
    $selected.push($key)
   End if
   $rowDisabled:=($flags=2) | ($flags=6)
   If ($rowDisabled)
    $disabled.push($key)
    $uneditable.push($key)
   End if
   If ((($flags=4) | ($flags=6)) & ($selectionMode#lk none))
    $unselectable.push($key)
    If (Not($singleClick) & Not($rowDisabled))
     $uneditable.push($key)
    End if
   End if
  End if
 End for
 If ($columns.length>0)
  $rowGeometry:=AXB_GridRowLayout($name; $columnsByID[$columns[0].id].number; $rows; $positions; $array)
 End if
End if
$rebound:=False
If ($state.binding#Null)
 $rebound:=Compare strings($binding.identity; $state.binding.identity; sk char codes)#0
 If ($array)
  If ($grouped)
   If (($state.binding.hierarchy=Null) || ($state.binding.hierarchy.length#$binding.hierarchy.length))
    $rebound:=True
   Else
    For ($i; 0; $binding.hierarchy.length-1)
     $previous:=$state.binding.hierarchy[$i]
     $pointer:=$binding.hierarchy[$i]
     $rebound:=$rebound | ($previous#$pointer)
    End for
   End if
  End if
  If (Value type($state.keyPointer)=Is pointer)
   $previous:=$state.keyPointer
   $rebound:=$rebound | ($previous#$keys)
   $previous:=$state.selectionPointer
   $rebound:=$rebound | ($previous#$selection)
   For each ($columnID; $columnsByID)
    If (($state.columns[$columnID]#Null) && (Value type($state.columns[$columnID].pointer)=Is pointer))
     $previous:=$state.columns[$columnID].pointer
     $pointer:=$columnsByID[$columnID].pointer
     $rebound:=$rebound | ($previous#$pointer)
    End if
   End for each
  End if
 Else
  $rebound:=$rebound | (Compare strings($binding.metaExpression; $state.binding.metaExpression; sk char codes)#0)
  If (($binding.meta#Null) | ($state.binding.meta#Null))
   $rebound:=$rebound | (New collection($binding.meta).indexOf($state.binding.meta)#0)
  End if
  If (($options.kind="collection") && ($state.binding.itemsByKey#Null))
   // Sorting/filtering can create a new collection of the same objects.
   // Preserve those identities; retire a reused key bound to another object.
   For each ($key; $binding.itemsByKey)
    If (OB Is defined($state.binding.itemsByKey; $key))
     $rebound:=$rebound | (New collection($binding.itemsByKey[$key]).indexOf($state.binding.itemsByKey[$key])#0)
    End if
   End for each
  End if
  If (($options.kind="collection") && ($state.binding.items#Null) && ($binding.items#Null) && Not($rebound) && (New collection($binding.items).indexOf($state.binding.items)#0))
   // Positional keys: the same position must still hold the same object. A sort in place
   // keeps the collection but moves its objects. indexOf from a position finds the same object
   // there at once, so an unchanged list costs one native call per row.
   For ($row; 0; New collection($binding.items.length; $state.binding.items.length).min()-1)
    If ($state.binding.items.indexOf($binding.items[$row]; $row)#$row)
     $rebound:=True
     break
    End if
   End for
  End if
  For each ($columnID; $columnsByID)
   If ($state.columns[$columnID]#Null)
    $rebound:=$rebound | (Compare strings($state.columns[$columnID].expression; $columnsByID[$columnID].expression; sk char codes)#0)
   End if
  End for each
 End if
 For each ($columnID; $columnsByID)
  If ($state.columns[$columnID]#Null)
   If (($state.columns[$columnID].value#Null) | ($columnsByID[$columnID].value#Null))
    $rebound:=$rebound | (New collection($state.columns[$columnID].value).indexOf($columnsByID[$columnID].value)#0)
   End if
  End if
 End for each
End if
If ($rebound)
 $state.generation:=Generate UUID
 $state.valueIssues:=New object
 $state.outlinePrevious:=Null
End if
If ($grouped)
 $capture:=AXB_OutlineCapture($name; $binding)
 If ($capture.ok)
  $outline:=AXB_OutlineRows($capture.snapshot; $state.outlinePrevious)
 Else
  $outline:=$capture
 End if
 If (Not($outline.ok))
  $state.generation:=Generate UUID
  $state.outlinePrevious:=Null
  $node.label:=$options.label+": "+$outline.message
  return
 End if
 If ($outline.requiresGeneration)
  $state.generation:=Generate UUID
  $state.valueIssues:=New object
 End if
 $state.outlinePrevious:=$outline
 $rows:=$outline.rows
 $positions:=$outline.positions
 $rowLayout:=$outline.layout
 $topology:=New collection
 For each ($key; $rows)
  $item:=$outline.outline[$key]
  $topology.push(New collection($item.parent; $item.level; $item.kind; $item.label; $item.expanded))
  $uneditable.push($key)
  If ($item.kind="leaf")
   $flags:=$capture.snapshot.flags[$positions[$key]-1]
   If (New collection(2; 6).indexOf($flags)>=0)
    $disabled.push($key)
   End if
  End if
 End for each
 $orderState:=JSON Stringify(New collection($rows; $columns; $topology))
Else
 If ($positionalRows)
  // Positional rows are "1" to the number of shown rows: their count is their order.
  $orderState:=JSON Stringify(New collection("positional"; $rows.length; $columns))
 Else
  $orderState:=JSON Stringify(New collection($rows; $columns))
 End if
End if
If (Compare strings($orderState; $state.orderState; sk char codes)#0)
 $state.order:=$state.order+1
 $state.orderState:=$orderState
 $state.valueIssues:=New object
End if
$state.binding:=$binding
$state.keyPointer:=$keys
$state.selectionPointer:=$selection
$state.positions:=$positions
$state.columns:=$columnsByID
$frames:=New object
$headers:=New object
$visible:=New collection
OBJECT GET COORDINATES(*; $name; $left; $top; $right; $bottom)
$headerHeight:=0
If (LISTBOX Get property(*; $name; lk display header)=1)
 $headerHeight:=LISTBOX Get headers height(*; $name; lk pixels)
End if
$bodyTop:=$top+$headerHeight
If (LISTBOX Get property(*; $name; lk display footer)=1)
 $bottom:=$bottom-LISTBOX Get footers height(*; $name; lk pixels)
End if
$right:=$right-New collection(0; LISTBOX Get property(*; $name; lk ver scrollbar width)).max()
$bottom:=$bottom-New collection(0; LISTBOX Get property(*; $name; lk hor scrollbar height)).max()
$clip:=New collection($left; $bodyTop; New collection(0; $right-$left).max(); New collection(0; $bottom-$bodyTop).max())
$locked:=LISTBOX Get locked columns(*; $name)
$lockedRight:=$left
If ($count>0)
 For ($i; 1; $locked)
  LISTBOX GET CELL COORDINATES(*; $name; $i+$coordinateOffset; 1; $left; $top; $right; $bottom)
  $lockedRight:=New collection($lockedRight; $right).max()
 End for
End if
// Headers exist even when the data has no rows. Read their real geometry
// independently of cell frames, then clip scrolling columns behind locks.
If ($headerHeight>0)
 For each ($item; $columns)
  $column:=$columnsByID[$item.id]
  OBJECT GET COORDINATES(*; $column.headerName; $left; $top; $right; $bottom)
  If ($column.number>$locked)
   $left:=New collection($left; $lockedRight).max()
  End if
  $left:=New collection($left; $clip[0]).max()
  $right:=New collection($right; $clip[0]+$clip[2]).min()
  If ($right>$left)
   $headers[$item.id]:=New collection($left; $bodyTop-$headerHeight; $right-$left; $headerHeight)
  End if
 End for each
End if
OBJECT GET SCROLL POSITION(*; $name; $first; $scrollColumn)
$first:=New collection(1; $first).max()
$visibleKeys:=$allKeys
$frameCount:=$count
If ($grouped)
 $first:=1
 $visibleKeys:=$rows
 $frameCount:=$rows.length
End if
For ($row; $first; $frameCount)
 $key:=$visibleKeys[$row-1]
 If (OB Is defined($positions; $key))
  $position:=$positions[$key]
  $rowFrames:=New object
  For each ($item; $columns)
   $column:=$columnsByID[$item.id]
   If ($grouped && ($outline.outline[$key].kind="group"))
    If ($item.id#$columns[0].id)
     continue
    End if
    $frame:=$outline.outline[$key].frame
    $left:=$frame[0]
    $top:=$frame[1]
    $right:=$left+$frame[2]
    $bottom:=$top+$frame[3]
   Else
    LISTBOX GET CELL COORDINATES(*; $name; $column.coordinateNumber; $position; $left; $top; $right; $bottom)
   End if
   If (($column.number>$locked) & Not($grouped && ($outline.outline[$key].kind="group")))
    $left:=New collection($left; $lockedRight).max()
   End if
   $left:=New collection($left; $clip[0]).max()
   $right:=New collection($right; $clip[0]+$clip[2]).min()
   $frame:=New collection($left; $top; New collection(0; $right-$left).max(); New collection(0; $bottom-$top).max())
   If (AXB_Intersects($frame; $clip))
    $top:=New collection($top; $clip[1]).max()
    $bottom:=New collection($bottom; $clip[1]+$clip[3]).min()
    $rowFrames[$item.id]:=New collection($left; $top; $right-$left; $bottom-$top)
   End if
  End for each
  If (OB Keys($rowFrames).length>0)
   $visible.push($key)
   $frames[$key]:=$rowFrames
  End if
  If ($top>=($clip[1]+$clip[3]))
   break
  End if
 End if
End for
If ($state.compactRows=Null)
 $reply:=AXB_Host("info"; New object)
 $state.compactRows:=($reply.ok=True) && (Value type($reply.nativeStatus)=Is text) && (Position("; compactGridRows 1;"; $reply.nativeStatus)>0)
End if
$descriptor:=New object("generation"; $state.generation; "order"; $state.order; "rows"; $rows; "columns"; $columns; "selected"; $selected; "visible"; $visible; "frames"; $frames; "headers"; $headers; "disabled"; $disabled; "unselectable"; $unselectable)
$descriptor.headerHeight:=$headerHeight
If ($binding.values#Null)
 $descriptor.values:=$binding.values
End if
$descriptor.uneditable:=$uneditable
If ($columns.length>0)
 If ($rowGeometry#Null)
  If ($rowGeometry.uniform#Null)
   If ($state.compactRows=True)
    // The plugin lays out rows of one height itself: two numbers in place of one pair per row.
    $descriptor.layout:=New object("uniformRows"; $rowGeometry.uniform; "columns"; $columnLayout)
   Else
    For ($i; 0; $rows.length-1)
     $rowLayout.push(New collection($rowGeometry.uniform[0]+($i*$rowGeometry.uniform[1]); $rowGeometry.uniform[1]))
    End for
   End if
  Else
   $rowLayout:=$rowGeometry.rows
  End if
 End if
 If ($descriptor.layout=Null)
  $descriptor.layout:=New object("rows"; $rowLayout; "columns"; $columnLayout)
 End if
End if
$descriptor.actions:=New object("select"; (LISTBOX Get property(*; $name; lk selection mode)>0) & Not($binding.noSelection=True); "reveal"; True; "edit"; True)
If ($grouped)
 $descriptor.outline:=$outline.outline
 // A leaf's selection is its backing row's selection element. A group row has no
 // element of its own, so groups are unselectable and never reported selected.
 // Leaves are selected from the keyboard, one at a time, through 4D's own events.
 For each ($key; $rows)
  If ($outline.outline[$key].kind="group")
   $descriptor.unselectable.push($key)
  Else
   If ($binding.selected[$positions[$key]-1])
    $descriptor.selected.push($key)
   End if
  End if
 End for each
 $descriptor.selectionMode:="single"
 $descriptor.actions:=New object("select"; ($selectionMode#lk none) & Not($binding.noSelection=True); "reveal"; False; "edit"; False; "disclose"; $state.setExpanded#Null)
End if
// Cell position alone survives loss of focus. The root resolves this table's
// exact live instance before adopting its non-text cell position.
If (Not($grouped) & Not(Is editing text) & (OBJECT Get name(Object with focus)=$name))
 LISTBOX GET CELL POSITION(*; $name; $c; $row)
 If (($row>0) & ($row<=$count))
  $key:=$allKeys[$row-1]
  If (OB Is defined($positions; $key))
   For each ($columnID; $columnsByID)
    If ($columnsByID[$columnID].number=$c)
     $node.cellFocus:=New object("row"; $key; "column"; $columnID)
    End if
   End for each
  End if
 End if
End if
$state.descriptor:=$descriptor
$node.grid:=$descriptor
If ($positionalRows & ($state.compactRows=True))
 If (($rows.length=0) || (($rows[0]="1") & ($rows[$rows.length-1]=String($rows.length))))
  // Positional rows are "1" to their count: send the count. Comparing, serializing and
  // validating 2,000 keys on every scroll cost more than the rest of the description.
  $node.grid:=New object
  For each ($property; $descriptor)
   If ($property#"rows")
    $node.grid[$property]:=$descriptor[$property]
   End if
  End for each
  $node.grid.rowCount:=$rows.length
 End if
End if
$node.enabled:=OBJECT Get enabled(*; $name)
$node.label:=$options.label
$state.valid:=True
OB REMOVE($result; "error")
