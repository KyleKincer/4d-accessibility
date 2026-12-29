// Whether the rows held for a classic selection may still be shown: its last read is kept until
// something says the records, or the highlight set, can have changed since. Reading them again
// starts a process and asks 4D Server for every row, so a description alone is no reason to.
#DECLARE($options : Object; $state : Object; $list : Object; $signature : Text; $highlight : Text) -> $current : Boolean
var $changes; $registry; $column : Object
var $name; $previousError; $rest : Text
var $names : Collection
var $age; $savedOK : Integer
$current:=False
$registry:=Null
If (AXB_FormRoots#Null)
 $registry:=AXB_FormRoots[String(Current form window)]
End if
If (($registry=Null) || ($registry.changes=Null))
 // Described outside the exchange that says what changed.
 return
End if
If (Compare strings(String($state.selectionSignature); $signature; sk char codes)#0)
 // Other rows, or another order.
 return
End if
$changes:=$registry.changes
$age:=Abs(Milliseconds-Num($state.selectionStarted))
If ((Num($state.selectionFailures)>0) & (Num($state.selectionFailures)<=3) & ($age>=(500*Num($state.selectionFailures))))
 // The last read failed: three more tries, each after a longer pause, then the periodic check's.
 return
End if
Case of
 : ($changes.action=True)
  // An action under way reads its own effect.
  return
 : (($changes.asked=True) & ($age>=500))
  // A client asks for values older than the plugin keeps them for.
  return
 : ($changes.verify=True)
  // The periodic check: a record changed elsewhere redraws nothing here.
  return
 : (OB Is defined($changes; "observed") && ($changes.observed=False))
  // Without 4D's drawing nothing names the list: read as often as an unchanged form is described.
  If ($age>=5000)
   return
  End if
 : (($changes.whole=True) | ($changes.names=Null))
  return
 Else
  // 4D drew the list box, or one of its columns, again.
  $names:=$changes.names
  If ($names.indexOf($options.objectName)>=0)
   return
  End if
  If ($list#Null)
   For each ($column; $list.columns)
    If ($names.indexOf($column.name)>=0)
     return
    End if
   End for each
  Else
   ARRAY TEXT($parts; 0)
   LISTBOX GET OBJECTS(*; $options.objectName; $parts)
   For each ($name; $names)
    If (Find in array($parts; $name)>0)
     return
    End if
   End for each
  End if
End case
If ($highlight#"")
 // The same records highlighted? Sets are compared where they are kept, without loading a record.
 $savedOK:=OK
 $previousError:=Method called on error(ek local)
 ON ERR CALL("AXB_WatchError"; ek local)
 Error:=0
 If (String($state.selectionHeld)="")
  // The set did not exist at the last read.
  $current:=Records in set($highlight)=0
 Else
  $rest:=Choose(Position("$"; $highlight)=1; "$"; "")+"AXB_Rest"
  DIFFERENCE($highlight; $state.selectionHeld; $rest)
  If (Error=0)
   $current:=(Records in set($rest)=0) & (Records in set($highlight)=Records in set($state.selectionHeld))
  End if
  CLEAR SET($rest)
 End if
 ON ERR CALL($previousError; ek local)
 OK:=$savedOK
 return
End if
$current:=True
