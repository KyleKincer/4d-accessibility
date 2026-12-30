// Whether the values held for a classic selection may be outdated. An edit made by another
// process or client redraws nothing here, so nothing reports it: ask when a client wants a value
// older than the plugin keeps one for, and on the periodic check of an unchanged form.
#DECLARE($state : Object) -> $outdated : Boolean
var $changes : Object
$outdated:=False
If ((AXB_FormRoots=Null) || (AXB_FormRoots[String(Current form window)]=Null))
 return
End if
$changes:=AXB_FormRoots[String(Current form window)].changes
If ($changes=Null)
 return
End if
$outdated:=($changes.verify=True) | (($changes.asked=True) & (Abs(Milliseconds-Num($state.selectionStarted))>=500))
