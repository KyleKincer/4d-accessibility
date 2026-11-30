// Vertical extents of a list box's shown rows, in form coordinates: [top, height] per row.
// Rows of one height, the usual case, are measured at three rows and laid out arithmetically,
// so describing a large list box costs the same as a small one. A list box whose rows can
// differ in height (a row height array, automatic row height) or whose samples disagree is
// measured row by row, as before.
// Returns uniform: [top, height] when every row is the same height, else rows: [[top, height]].
#DECLARE($name : Text; $column : Integer; $rows : Collection; $positions : Object; $array : Boolean) -> $layout : Object
var $left; $top; $right; $bottom; $first; $height; $sample; $index : Integer
var $samples : Collection
var $uniform : Boolean
var $heights : Pointer
var $key : Text
$layout:=New object
If ($rows.length=0)
 $layout.rows:=New collection
 return
End if
// Automatic row height applies to every list box kind (collections and entity selections since
// 19 R8); a row height array only to arrays.
$uniform:=LISTBOX Get property(*; $name; lk auto row height)#lk yes
If ($uniform & $array)
 $heights:=LISTBOX Get array(*; $name; lk row height array)
 $uniform:=Is nil pointer($heights)
End if
If ($uniform)
 LISTBOX GET CELL COORDINATES(*; $name; $column; $positions[$rows[0]]; $left; $first; $right; $bottom)
 $height:=$bottom-$first
 $uniform:=$height>0
 // Hidden rows take no space: shown row i starts i heights below the first.
 // Seventeen rows spread over the list, the last included, must each sit where one height per row
 // puts them. An array list box can still be given a row height by LISTBOX SET ROW HEIGHT without
 // a row height array; rows between samples whose changes cancel out would keep their computed
 // place. Only off-screen rows use this layout: shown rows' frames are always measured.
 $samples:=New collection
 For ($index; 1; 16)
  $samples.push(Int(($rows.length-1)*$index/16))
 End for
 For each ($sample; $samples.distinct())
  If ($uniform & ($sample>0))
   LISTBOX GET CELL COORDINATES(*; $name; $column; $positions[$rows[$sample]]; $left; $top; $right; $bottom)
   $uniform:=(($top-$first)=($sample*$height)) & (($bottom-$top)=$height)
  End if
 End for each
End if
If ($uniform)
 $layout.uniform:=New collection($first; $height)
 return
End if
$layout.rows:=New collection
For each ($key; $rows)
 LISTBOX GET CELL COORDINATES(*; $name; $column; $positions[$key]; $left; $top; $right; $bottom)
 $layout.rows.push(New collection($top; $bottom-$top))
End for each
