// Whether AreaList hides this cell's text as a password: its format is a single bullet, set on
// the cell, on the column or as the area's default for the column's type, which the column's
// resolved format holds. Rows have no format. The old %password font counts too, on the cell,
// its row or its column. A setting that cannot be read counts as hidden.
// These getters return an error, where the text getters open the debugger.
#DECLARE($area : Integer; $row : Integer; $number : Integer) -> $protected : Boolean
var $value : Text
var $error; $i : Integer
$protected:=True
For ($i; 1; 7)
 $value:=""
 Case of
  : ($i=1)
   $error:=AL_GetColumnPtrProperty($area; $number; ALP_Column_FormatResolved; ->$value)
  : ($i=2)
   $error:=AL_GetCellPtrProperty($area; $row; $number; ALP_Cell_FormatResolved; ->$value)
  : ($i=3)
   $error:=AL_GetColumnPtrProperty($area; $number; ALP_Column_Format; ->$value)
  : ($i=4)
   $error:=AL_GetCellPtrProperty($area; $row; $number; ALP_Cell_Format; ->$value)
  : ($i=5)
   $error:=AL_GetColumnPtrProperty($area; $number; ALP_Column_FontName; ->$value)
  : ($i=6)
   $error:=AL_GetCellPtrProperty($area; $row; $number; ALP_Cell_FontName; ->$value)
  : ($i=7)
   $error:=AL_GetRowPtrProperty($area; $row; ALP_Row_FontName; ->$value)
 End case
 If ($error#0)
  return
 End if
 If (Length($value)=1)
  If (Character code($value)=8226)
   return
  End if
 End if
 If ($value="%password")
  return
 End if
End for
$protected:=False
