// Array-backed AreaList provider. Vendor calls run in the owning host form;
// native accessibility readers consume only the published descriptor/pages.
#DECLARE($operation : Text; $options : Object; $state : Object; $request : Object) -> $result : Object
var $node; $columnsByID; $column; $known; $positions; $frames; $headers; $rowFrames; $descriptor; $item; $cell; $editor; $metadata : Object
var $rows; $columns; $selected; $visible; $rowLayout; $columnLayout; $bindings; $allKeys; $shownValues : Collection
var $handle; $keys; $previous : Pointer
var $area; $error; $count; $columnCount; $row; $i; $number; $originX; $originY; $locked; $keyColumn; $entryRow; $entryColumn; $display; $entry; $kind; $visibleIndex; $first; $table; $places; $gone; $lastRow; $shownFirst : Integer
var $left; $top; $width; $height; $scrollTop; $scrollLeft; $offset; $columnLeft; $columnWidth; $rowTop; $rowHeight; $headerHeight; $lockedRight; $x; $y; $right; $bottom; $layoutHeight : Real
var $name; $key; $id; $label; $orderState; $format : Text
var $rebound; $typed; $editable; $checkbox; $focusable; $positional; $calculated; $fallbackEmpty; $secret; $uniform; $compact; $changed; $shown; $fields; $field : Boolean
ARRAY LONGINT($grid; 0)
ARRAY LONGINT($selection; 0)
ARRAY LONGINT($levels; 0)
ARRAY LONGINT($expanded; 0)
ARRAY POINTER($sources; 0)
ARRAY LONGINT($hidden; 0)
If ($operation="ping")
 return New object("ok"; True; "provider"; "areaList")
End if
If ($operation="probe")
 $result:=New object("ok"; True; "isAreaList"; False; "rows"; 0)
 If (($options=Null) || (Value type($options.objectName)#Is text))
  return
 End if
 $name:=$options.objectName
 If (OBJECT Get type(*; $name)#Object type plugin area)
  return
 End if
 $handle:=OBJECT Get pointer(Object named; $name)
 If (Is nil pointer($handle) || (New collection(Is real; Is integer; Is longint).indexOf(Value type($handle->))<0))
  return
 End if
 $area:=$handle->
 If (($area=0) || (AL_GetAreaLongProperty($area; ALP_Area_IsArea)#1))
  return
 End if
 $result.isAreaList:=True
 $result.rows:=AL_GetAreaLongProperty($area; ALP_Area_Rows)
 return
End if
$result:=New object("ok"; True; "nodes"; New collection; "pages"; New collection; "status"; "rejected"; "message"; "AreaList is unavailable")
If ($operation#"describe")
 return AXB_ALPGridAction($operation; $options; $state; $request)
End if
$state.valid:=False
$name:=$options.objectName
$node:=AXB_ALPNode($name; $options.id; $options.label)
$node.objectName:=$name
$node.enabled:=False
$node.label:=$options.label+": grid provider requires a flat array-backed AreaList"
$result.nodes.push($node)
If (OBJECT Get type(*; $name)#Object type plugin area)
 return
End if
$handle:=OBJECT Get pointer(Object named; $name)
If (Is nil pointer($handle))
 return
End if
If (New collection(Is real; Is integer; Is longint).indexOf(Value type($handle->))<0)
 return
End if
$area:=$handle->
If (($area=0) || (AL_GetAreaLongProperty($area; ALP_Area_IsArea)#1))
 return
End if
$error:=AL_GetAreaPtrProperty($area; ALP_Area_DataSource; ->$kind)
If (($error=0) & (New collection(3; 4).indexOf($kind)>=0))
 // A collection or an entity selection: only AreaList can read those rows.
 $node.label:=$options.label
 $node.enabled:=OBJECT Get enabled(*; $name)
 return
End if
If ((AL_GetAreaLongProperty($area; ALP_Area_Transposed)#0) | ((AL_GetAreaLongProperty($area; ALP_Area_SelType)#0) & ($options.auto#True)) | (AL_GetAreaLongProperty($area; ALP_Area_RowsInGrid)#1) | (AL_GetAreaLongProperty($area; ALP_Area_DontSortArrays)#0))
 return
End if
$error:=AL_GetObjects2($area; ALP_Object_Hierarchy; $levels; $expanded)
If (($error#0) | (Size of array($levels)>0) | (AL_GetAreaLongProperty($area; ALP_Area_AutoHierarchy)#0))
 return
End if
$columnCount:=AL_GetAreaLongProperty($area; ALP_Area_Columns)
$count:=AL_GetAreaLongProperty($area; ALP_Area_Rows)
$positional:=($options.positionalKeys=True) & Not(OB Is defined($options; "keys"))
$fields:=False
If (Not($positional))
 If (Value type($options.keys)#Is pointer)
  return
 End if
 $keys:=$options.keys
 If (Is nil pointer($keys))
  return
 End if
 If (New collection(Text array; Integer array; LongInt array).indexOf(Type($keys->))<0)
  $node.label:=$options.label+": keys require a Text, Integer or LongInt array"
  return
 End if
 If (Size of array($keys->)#$count)
  return
 End if
End if
$error:=AL_GetObjects($area; ALP_Object_Columns; $sources)
If (($error#0) | (Size of array($sources)#$columnCount))
 return
End if
$keyColumn:=0
If (Not($positional))
 If (OB Is defined($options; "keyColumn"))
  $keyColumn:=$options.keyColumn
  If (($keyColumn<1) | ($keyColumn>$columnCount))
   $node.label:=$options.label+": key column binding changed"
   return
  End if
  If ($sources{$keyColumn}#$keys)
   $node.label:=$options.label+": key column binding changed"
   return
  End if
 Else
  // Legacy vendor setup can omit blank columns and shift physical numbers.
  // Resolve the caller's key array against the actual live column bindings.
  For ($i; 1; $columnCount)
   If ($sources{$i}=$keys)
    If ($keyColumn#0)
     $node.label:=$options.label+": key array has more than one column binding"
     return
    End if
    $keyColumn:=$i
   End if
  End for
  If ($keyColumn=0)
   $node.label:=$options.label+": key array is not bound to the area"
   return
  End if
 End if
End if
If (Not($positional))
 // Each row's identifier holds its key, so a password's cannot serve. The first row tells the
 // column's settings, and each row its own format.
 For ($row; 1; $count)
  $secret:=False
  If ($row=1)
   $secret:=AXB_ALPProtected($area; $row; $keyColumn)
  Else
   $format:=""
   $error:=AL_GetCellPtrProperty($area; $row; $keyColumn; ALP_Cell_FormatResolved; ->$format)
   $secret:=$error#0
   If (Length($format)=1)
    $secret:=$secret | (Character code($format)=8226)
   End if
  End if
  If ($secret)
   $node.label:=$options.label+": row keys are protected text"
   return
  End if
 End for
End if
$error:=AL_GetObjects($area; ALP_Object_Grid; $grid)
If ($error#0)
 return
End if
If (AL_GetAreaLongProperty($area; ALP_Area_SelType)=0)
 $error:=AL_GetObjects($area; ALP_Object_Selection; $selection)
 If ($error#0)
  return
 End if
End if
// Source text is unavailable for calculated columns. Compare the actual
// pointers already returned by the vendor, retaining them only in the host.
$rebound:=False
If ($state.binding#Null)
 $rebound:=($state.area#$area) | ($state.binding.length#$columnCount) | ($state.positionalKeys#$positional)
 If (Not($positional) & Not($rebound))
  $previous:=$state.keyPointer
  $rebound:=($previous#$keys)
 End if
End if
$bindings:=New collection
For ($i; 1; $columnCount)
 $bindings.push($sources{$i})
 If (($state.binding#Null) && Not($rebound))
  $previous:=$state.binding[$i-1]
  $rebound:=($previous#$sources{$i})
 End if
End for
If ($rebound)
 $state.generation:=Generate UUID
End if
$state.binding:=$bindings
If ($positional)
 OB REMOVE($state; "keyPointer")
Else
 $state.keyPointer:=$keys
End if
$state.positionalKeys:=$positional
$state.area:=$area
$originX:=0
$originY:=0
CONVERT COORDINATES($originX; $originY; XY Current form; XY Current window)
$left:=AL_GetAreaRealProperty($area; ALP_Area_ListLeft)-$originX
$top:=AL_GetAreaRealProperty($area; ALP_Area_ListTop)-$originY
$width:=AL_GetAreaRealProperty($area; ALP_Area_ListWidth)
$height:=AL_GetAreaRealProperty($area; ALP_Area_ListHeight)
$scrollTop:=AL_GetAreaRealProperty($area; ALP_Area_ScrollTop)
$scrollLeft:=AL_GetAreaRealProperty($area; ALP_Area_ScrollLeft)
$locked:=AL_GetAreaLongProperty($area; ALP_Area_ColsLocked)
If (AL_GetAreaLongProperty($area; ALP_Area_ScrollColumns)#0)
 // This area scrolls sideways by whole columns, and counts them: it is that many columns' width,
 // after the locked ones.
 $i:=$locked+1
 $places:=$scrollLeft
 $scrollLeft:=0
 While (($places>0) & ($i<=Size of array($grid)))
  $number:=$grid{$i}
  If (($number<1) | ($number>$columnCount))
   return
  End if
  If (AL_GetColumnLongProperty($area; $number; ALP_Column_Visible)=1)
   $scrollLeft:=$scrollLeft+AL_GetColumnRealProperty($area; $number; ALP_Column_Width)
   $places:=$places-1
  End if
  $i:=$i+1
 End while
End if
$headerHeight:=0
If (AL_GetAreaLongProperty($area; ALP_Area_HideHeaders)=0)
 $headerHeight:=AL_GetRowRealProperty($area; 0; ALP_Row_Height)
End if
$editable:=(AL_GetAreaLongProperty($area; ALP_Area_ReadOnly)%2)=0
$columns:=New collection
$columnLayout:=New collection
$columnsByID:=New object
$headers:=New object
$known:=New object
$offset:=0
$lockedRight:=$left
For ($i; 1; Size of array($grid))
 $number:=$grid{$i}
 If (($number<1) | ($number>$columnCount))
  return
 End if
 If (AL_GetColumnLongProperty($area; $number; ALP_Column_Visible)=1)
  // Repeated columns and multiline/spanned grids need their own cell map.
  $id:="column."+String($number)
  If (OB Is defined($known; $id))
   return
  End if
  $known[$id]:=True
  $columnWidth:=AL_GetColumnRealProperty($area; $number; ALP_Column_Width)
  If ($columnWidth<=0)
   continue
  End if
  $columnLeft:=$left+$offset
  If ($i>$locked)
   $columnLeft:=$columnLeft-$scrollLeft
  Else
   $lockedRight:=$columnLeft+$columnWidth
  End if
  $offset:=$offset+$columnWidth
  $metadata:=New object
  If ($options.columns#Null)
   If ($options.columns[String($number)]#Null)
    $metadata:=$options.columns[String($number)]
   End if
  End if
  // Decorative spacers still occupy their real width in the vendor grid.
  If ($metadata.decorative=True)
   continue
  End if
  $calculated:=False
  $fallbackEmpty:=False
  $field:=False
  If (Not(Is nil pointer($sources{$number})))
   RESOLVE POINTER($sources{$number}; $name; $table; $error)
   $field:=$error>0
   $fields:=$fields | $field
   $name:=$options.objectName
   // Neither a field nor an array: Size of array would raise an error.
   If (Not($field) && (New collection(Text array; Real array; Integer array; LongInt array; Boolean array; Date array; Time array; Picture array; Pointer array; Object array; Blob array; Array 2D; String array).indexOf(Type($sources{$number}->))<0))
    $node.label:=$options.label
    $node.enabled:=OBJECT Get enabled(*; $name)
    return
   End if
  End if
  If (Is nil pointer($sources{$number}))
   If ($metadata.value=Null)
    $fallbackEmpty:=True
   End if
  Else
   If ($metadata.value=Null)
    If ((AL_GetColumnLongProperty($area; $number; ALP_Column_Calculated)#0) | $field)
     $calculated:=True
    Else
     If (New collection(Text array; Real array; Integer array; LongInt array; Boolean array; Date array; Time array).indexOf(Type($sources{$number}->))<0)
      $fallbackEmpty:=True
     End if
    End if
   Else
    If (New collection(Text array; Real array; Integer array; LongInt array; Boolean array; Date array; Time array; Picture array).indexOf(Type($sources{$number}->))<0)
     return
    End if
   End if
   // && stops at the first false: a field or another source is not an array to measure.
   If (Not($fallbackEmpty) && Not($calculated) && (Size of array($sources{$number}->)#$count))
    return
   End if
  End if
  $label:=AL_GetColumnTextProperty($area; $number; ALP_Column_HeaderText)
  If ($metadata.label#Null)
   $label:=$metadata.label
  End if
  If ($label="")
   $label:="Column "+String($columns.length+1)
  End if
  $kind:=-1
  If (Not(Is nil pointer($sources{$number})))
   $kind:=Type($sources{$number}->)
  End if
  $display:=AL_GetColumnLongProperty($area; $number; ALP_Column_DisplayControl)
  $entry:=AL_GetColumnLongProperty($area; $number; ALP_Column_EntryControl)
  $checkbox:=Not($fallbackEmpty) & Not($calculated) & (New collection(Boolean array; Integer array; LongInt array).indexOf($kind)>=0) & (New collection(0; 1; 2; 4).indexOf($display)>=0) & (New collection(0; 1).indexOf($entry)>=0) & ($metadata.value=Null)
  $focusable:=$checkbox & (New collection(0; 1; 2).indexOf($display)>=0) & (AL_GetColumnLongProperty($area; $number; ALP_Column_FocusableCheckbox)=1)
  $typed:=Not($fallbackEmpty) & Not($calculated) & (New collection(Text array; Real array; Integer array; LongInt array; Date array; Time array).indexOf($kind)>=0)
  $typed:=$typed & Not($checkbox)
  $typed:=$typed & (AL_GetColumnLongProperty($area; $number; ALP_Column_Attributed)=0) & ($metadata.value=Null)
  $columns.push(New object("id"; $id; "label"; $label; "enabled"; True; "editable"; ($typed | $checkbox) & $editable))
  If ($metadata.automationKey#Null)
   $columns[$columns.length-1].automationKey:=$metadata.automationKey
  End if
  $columnLayout.push(New collection($columnLeft; $columnWidth))
  $column:=New object("number"; $number; "gridCell"; $i; "left"; $columnLeft; "width"; $columnWidth; "locked"; $i<=$locked; "typed"; $typed; "calculated"; $calculated; "fallbackEmpty"; $fallbackEmpty; "field"; $field)
  $column.value:=$metadata.value
  $column.checkbox:=$checkbox
  If ($field)
   // Read only: a list of fields saves its records itself.
   $column.typed:=New collection(Is alpha field; Is text; Is real; Is integer; Is longint; Is date; Is time).indexOf($kind)>=0
   $column.shownCheckbox:=($kind=Is Boolean) & (New collection(0; 1; 2).indexOf($display)>=0)
  End if
  $column.focusable:=$focusable
  $column.source:=$sources{$number}
  $columnsByID[$id]:=$column
  $x:=New collection($left; $columnLeft).max()
  If ($i>$locked)
   $x:=New collection($x; $lockedRight).max()
  End if
  $right:=New collection($left+$width; $columnLeft+$columnWidth).min()
  If (($right>$x) & ($headerHeight>0))
   $headers[$id]:=New collection($x; $top-$headerHeight; $right-$x; $headerHeight)
  End if
 End if
End for
$rows:=New collection
$rowLayout:=New collection
$selected:=New collection
$visible:=New collection
$frames:=New object
$positions:=New object
$known:=New object
$allKeys:=New collection
$compact:=False
$first:=1
$places:=$count
If ($positional & ($count>100000))
 // Every row has a key in the plugin, whose limit is shared by a window's lists.
 return
End if
If ($positional & ($state.compactRows=True) & ($count>0))
 // The plugin takes rows keyed by their place as a count and one height. A row's own getters are
 // called for the rows on screen only. Hidden rows have no place.
 $error:=AL_GetObjects($area; ALP_Object_RowHide; $hidden)
 If (($error#0) | ((Size of array($hidden)#0) & (Size of array($hidden)#$count)))
  return
 End if
 $gone:=0
 $changed:=($state.places=Null) || ($state.places.count#$count)
 For ($row; 1; Size of array($hidden))
  If ($hidden{$row}#0)
   If (Not($changed))
    $changed:=($gone>=$state.places.hidden.length) || ($state.places.hidden[$gone]#$row)
   End if
   $gone:=$gone+1
  End if
 End for
 $changed:=$changed || ($state.places.hidden.length#$gone)
 $places:=$count-$gone
 $first:=AL_GetAreaLongProperty($area; ALP_Area_TopRow)
 If ($first<1)
  $first:=1
 End if
 // Rows of one height, as nearly all lists have, are exact everywhere. Otherwise a short list is
 // read row by row below, and in a long one only the frames of rows off screen are estimated.
 $rowHeight:=AL_GetRowRealProperty($area; 1; ALP_Row_Height)
 $uniform:=($gone=0) & ($rowHeight>0) & (AL_GetRowRealProperty($area; $count; ALP_Row_RowOffset)=(($count-1)*$rowHeight)) & (AL_GetRowRealProperty($area; $count; ALP_Row_Height)=$rowHeight)
 $row:=$first
 While ($uniform & ($row<=$count))
  $rowTop:=AL_GetRowRealProperty($area; $row; ALP_Row_RowOffset)
  $uniform:=($rowTop=(($row-1)*$rowHeight)) & (AL_GetRowRealProperty($area; $row; ALP_Row_Height)=$rowHeight)
  $row:=Choose(($rowTop-$scrollTop)>=$height; $count+1; $row+1)
 End while
 $compact:=($places>0) & ($uniform | $fields | ($count>2000))
End if
If ($compact)
 If (Not($uniform))
  $rowHeight:=(AL_GetRowRealProperty($area; $count; ALP_Row_RowOffset)+AL_GetRowRealProperty($area; $count; ALP_Row_Height))/$places
  If ($rowHeight<=0)
   return
  End if
 End if
 If ($changed)
  $item:=New object("count"; $count; "hidden"; New collection; "rows"; New collection; "keys"; New collection.resize($count; ""); "positions"; New object)
  For ($row; 1; $count)
   $secret:=False
   If ($gone>0)
    $secret:=$hidden{$row}#0
   End if
   If ($secret)
    $item.hidden.push($row)
   Else
    $key:=String($item.rows.length+1)
    $item.rows.push($key)
    $item.keys[$row-1]:=$key
    $item.positions[$key]:=$row
   End if
  End for
  $state.places:=$item
 End if
 $rows:=$state.places.rows
 $allKeys:=$state.places.keys
 $positions:=$state.places.positions
 $layoutHeight:=$rowHeight
 For ($i; 1; Size of array($selection))
  If (($selection{$i}>0) & ($selection{$i}<=$count))
   If ($allKeys[$selection{$i}-1]#"")
    $selected.push($allKeys[$selection{$i}-1])
   End if
  End if
 End for
Else
 $first:=1
 If ($positional)
  If ($fields & ($count>0))
   return  // Reading each row could load its record.
  End if
  $allKeys:=New collection.resize($count; "")
 Else
  ARRAY TO COLLECTION($allKeys; $keys->)
 End if
End if
$visibleIndex:=0
For ($row; $first; $count)
 $shown:=True
 Case of
  : ($compact)
   $key:=$allKeys[$row-1]
   $shown:=$key#""
  : ($positional)
   $shown:=(AL_GetRowLongProperty($area; $row; ALP_Row_Hide)=0) && (AL_GetRowRealProperty($area; $row; ALP_Row_Height)>0)
   If ($shown)
    $visibleIndex:=$visibleIndex+1
    $key:=String($visibleIndex)
   Else
    $key:="_axb_hidden_"+String($row)
   End if
   $allKeys[$row-1]:=$key
  Else
   If (Type($keys->)=Text array)
    $key:=$allKeys[$row-1]
   Else
    // Integer identity is normalized only in the descriptor. Keep the original
    // bound array and vendor sort/insert/delete behavior unchanged.
    $key:=String($allKeys[$row-1])
   End if
   $allKeys[$row-1]:=$key
   If (($key="") | (Length($key)>256) | OB Is defined($known; $key))
    $node.label:=$options.label+": row keys must be unique nonempty text"
    return
   End if
   $known[$key]:=True
   $shown:=AL_GetRowLongProperty($area; $row; ALP_Row_Hide)=0
 End case
 If (Not($shown))
  continue
 End if
 $rowHeight:=AL_GetRowRealProperty($area; $row; ALP_Row_Height)
 If ($rowHeight<=0)
  continue
 End if
 $rowTop:=$top+AL_GetRowRealProperty($area; $row; ALP_Row_RowOffset)-$scrollTop
 If ($compact)
  If ($rowTop>=($top+$height))
   break
  End if
  If ($rowLayout.length=0)
   $shownFirst:=Num($key)-1
  End if
  $rowLayout.push(New collection($rowTop; $rowHeight))
 Else
  $rows.push($key)
  $rowLayout.push(New collection($rowTop; $rowHeight))
  $positions[$key]:=$row
  If (Find in array($selection; $row)>0)
   $selected.push($key)
  End if
 End if
 If (($rowTop<($top+$height)) & (($rowTop+$rowHeight)>$top))
  $lastRow:=$row
  $rowFrames:=New object
  For each ($item; $columns)
   $column:=$columnsByID[$item.id]
   $x:=New collection($left; $column.left).max()
   If (Not($column.locked))
    $x:=New collection($x; $lockedRight).max()
   End if
   $right:=New collection($left+$width; $column.left+$column.width).min()
   $y:=New collection($top; $rowTop).max()
   $bottom:=New collection($top+$height; $rowTop+$rowHeight).min()
   If (($right>$x) & ($bottom>$y))
    $rowFrames[$item.id]:=New collection($x; $y; $right-$x; $bottom-$y)
   End if
  End for each
  If (OB Keys($rowFrames).length>0)
   $frames[$key]:=$rowFrames
   $visible.push($key)
  End if
 End if
End for
$orderState:=JSON Stringify(New collection(Choose($compact; New collection($count; $places); $rows); $columns))
If (Compare strings($orderState; $state.orderState; sk char codes)#0)
 $state.order:=$state.order+1
 $state.orderState:=$orderState
End if
$descriptor:=New object("generation"; $state.generation; "order"; $state.order; "rows"; $rows; "columns"; $columns; "selected"; $selected; "visible"; $visible; "frames"; $frames; "headers"; $headers; "disabled"; New collection; "unselectable"; New collection; "actions"; New object("select"; AL_GetAreaLongProperty($area; ALP_Area_SelType)=0; "reveal"; True; "edit"; $editable))
If ($columns.length>0)
 If ($compact)
  $descriptor.layout:=New object("uniformRows"; New collection($top-$scrollTop; $layoutHeight); "columns"; $columnLayout)
  If (Not($uniform) & ($rowLayout.length>0))
   $descriptor.layout.shownRows:=New object("first"; $shownFirst; "extents"; $rowLayout)
  End if
 Else
  $descriptor.layout:=New object("rows"; $rowLayout; "columns"; $columnLayout)
 End if
End if
If ($positional)
 // Places keep their keys while a sort moves the rows under them, and a list of fields has the
 // values of the rows on screen only: values read before either changed are read again.
 $state.firstRow:=$first
 $state.lastRow:=$lastRow
 $label:=AL_GetAreaTextProperty($area; ALP_Area_SortList)
 If ($fields)
  $label:=$label+":"+String($state.firstRow)+":"+String($state.lastRow)
  // A new order or selection can put other records on the same rows. AreaList holds the rows on
  // screen, so reading them loads nothing. Only their digest is kept, and it is not published.
  $shownValues:=New collection
  For each ($item; $columns)
   $number:=$columnsByID[$item.id].number
   $format:=""
   $error:=AL_GetColumnPtrProperty($area; $number; ALP_Column_FormatResolved; ->$format)
   $secret:=($error#0)
   If (Not($secret))
    If (Length($format)=1)
     $secret:=Character code($format)=8226
    End if
   End if
   If (Not($secret))
    For ($row; $first; $lastRow)
     $format:=""
     $error:=AL_GetCellPtrProperty($area; $row; $number; ALP_Cell_FormattedValue; ->$format)
     If ($error=0)
      $shownValues.push($format)
     Else
      $shownValues.push(Null)
     End if
    End for
   End if
  End for each
  $label:=$label+":"+Generate digest(JSON Stringify($shownValues); SHA256 digest)
 End if
 If (Compare strings($label; String($state.valuesOf); sk char codes)#0)
  $state.valuesOf:=$label
  $state.values:=Num($state.values)+1
  $state.retries:=0
 Else
  // A cell AreaList never has a value for, such as one whose callback fails, is not asked for ever.
  If (($state.unsettled=True) & (Num($state.retries)<10))
   $state.values:=Num($state.values)+1
   $state.retries:=Num($state.retries)+1
  End if
 End if
 $state.unsettled:=False
 $descriptor.values:=$state.values
End if
$state.descriptor:=$descriptor
$state.positions:=$positions
$state.rowKeys:=$allKeys
$state.columns:=$columnsByID
$state.valid:=True
$node.grid:=$descriptor
If ($compact)
 $node.grid:=New object
 For each ($id; $descriptor)
  If ($id#"rows")
   $node.grid[$id]:=$descriptor[$id]
  End if
 End for each
 $node.grid.rowCount:=$rows.length
End if
$node.enabled:=OBJECT Get enabled(*; $name)
$node.label:=$options.label
If ((AL_GetAreaLongProperty($area; ALP_Area_Selected)=1) & (AL_GetAreaLongProperty($area; ALP_Area_EntryInProgress)=1))
 $entryRow:=AL_GetAreaLongProperty($area; ALP_Area_EntryRow)
 $entryColumn:=AL_GetAreaLongProperty($area; ALP_Area_EntryColumn)
 If (($entryRow>0) && ($entryRow<=$count) && OB Is defined($state.positions; $allKeys[$entryRow-1]))
  $cell:=New object("objectName"; $name; "row"; $allKeys[$entryRow-1]; "column"; "column."+String($entryColumn); "generation"; $state.generation; "state"; $state)
  $column:=$state.columns[$cell.column]
  If (($column#Null) && $column.checkbox)
   $editor:=AXB_ALPGridValue($state; $column; $entryRow)
   If ($editor.ok & $editor.active)
    $node.editor:=New object("row"; $cell.row; "column"; $cell.column)
   End if
  Else
   $editor:=AXB_ALPEditor($cell; "read"; Null)
   If ($editor.protected=True)
    // The open cell is known, its text is not: only that it is a secure field is published.
    $node.editor:=New object("row"; $cell.row; "column"; $cell.column; "protected"; True)
   End if
   If ($editor.active)
    $node.editor:=New object("row"; $cell.row; "column"; $cell.column; "value"; $editor.text; "selection"; New collection($editor.start-1; $editor.end-$editor.start))
   End if
  End if
 End if
End if
