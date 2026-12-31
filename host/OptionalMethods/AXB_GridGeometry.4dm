// Translate actual layout bounds separately from clipped viewport geometry.
#DECLARE($grid : Object; $offset : Collection; $clip : Collection) -> $result : Object
var $frames; $headers; $cells; $outline; $item : Object
var $row; $column; $property : Text
var $frame; $rows; $columns : Collection
var $left; $top; $right; $bottom : Real
// A shallow copy: the parts translated below are replaced, and the rest (row keys, selection,
// row states) is shared, never changed. A deep copy cost one object per row on every scroll.
$result:=New object
For each ($property; $grid)
 $result[$property]:=$grid[$property]
End for each
If ($grid.outline#Null)
 $outline:=New object
 For each ($row; $grid.outline)
  $item:=OB Copy($grid.outline[$row])
  If ($item.frame#Null)
   $frame:=$item.frame
   // Logical group bounds stay unclipped, including disclosed offscreen rows.
   $item.frame:=New collection($frame[0]+$offset[0]; $frame[1]+$offset[1]; $frame[2]; $frame[3])
  End if
  $outline[$row]:=$item
 End for each
 $result.outline:=$outline
End if
If ($grid.layout#Null)
 $columns:=New collection
 For each ($frame; $grid.layout.columns)
  $columns.push(New collection($frame[0]+$offset[0]; $frame[1]))
 End for each
 If ($grid.layout.uniformRows#Null)
  // Rows of one height: only their origin moves.
  $result.layout:=New object("uniformRows"; New collection($grid.layout.uniformRows[0]+$offset[1]; $grid.layout.uniformRows[1]); "columns"; $columns)
  If ($grid.layout.shownRows#Null)
   $rows:=New collection
   For each ($frame; $grid.layout.shownRows.extents)
    $rows.push(New collection($frame[0]+$offset[1]; $frame[1]))
   End for each
   $result.layout.shownRows:=New object("first"; $grid.layout.shownRows.first; "extents"; $rows)
  End if
 Else
  $rows:=$grid.layout.rows
  If ($offset[1]#0)
   $rows:=New collection
   For each ($frame; $grid.layout.rows)
    $rows.push(New collection($frame[0]+$offset[1]; $frame[1]))
   End for each
  End If
  $result.layout:=New object("rows"; $rows; "columns"; $columns)
 End if
End if
$frames:=New object
$headers:=New object
$result.visible:=New collection
For each ($row; $grid.visible)
 $cells:=New object
 For each ($column; $grid.frames[$row])
  $frame:=$grid.frames[$row][$column]
  $left:=$frame[0]+$offset[0]
  $top:=$frame[1]+$offset[1]
  $right:=$left+$frame[2]
  $bottom:=$top+$frame[3]
  If ($clip#Null)
   $left:=New collection($left; $clip[0]).max()
   $top:=New collection($top; $clip[1]).max()
   $right:=New collection($right; $clip[0]+$clip[2]).min()
   $bottom:=New collection($bottom; $clip[1]+$clip[3]).min()
  End if
  If (($right>$left) & ($bottom>$top))
   $cells[$column]:=New collection($left; $top; $right-$left; $bottom-$top)
  End if
 End for each
 If (OB Keys($cells).length>0)
  $frames[$row]:=$cells
  $result.visible.push($row)
 End if
End for each
For each ($column; $grid.headers)
 $frame:=$grid.headers[$column]
 $left:=$frame[0]+$offset[0]
 $top:=$frame[1]+$offset[1]
 $right:=$left+$frame[2]
 $bottom:=$top+$frame[3]
 If ($clip#Null)
  $left:=New collection($left; $clip[0]).max()
  $top:=New collection($top; $clip[1]).max()
  $right:=New collection($right; $clip[0]+$clip[2]).min()
  $bottom:=New collection($bottom; $clip[1]+$clip[3]).min()
 End if
 If (($right>$left) & ($bottom>$top))
  $headers[$column]:=New collection($left; $top; $right-$left; $bottom-$top)
 End if
End for each
$result.frames:=$frames
$result.headers:=$headers
