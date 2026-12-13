with Ada.Calendar.Conversions;
with Ada.Strings;
with Ada.Strings.Fixed;
with Interfaces.C;

package body Archive.Display_Text is

   function Epoch_Time (Seconds : String; Value : out Ada.Calendar.Time) return Boolean is
      Text : constant String := Ada.Strings.Fixed.Trim (Seconds, Ada.Strings.Both);
   begin
      Value := Ada.Calendar.Clock;
      --  Digits, after an optional minus: a time before 1970.
      if Text = "" or else Text'Length > 18
        or else not (for all Index in Text'Range =>
                       Text (Index) in '0' .. '9' or else (Text (Index) = '-' and then Index = Text'First))
      then
         return False;
      end if;
      Value := Ada.Calendar.Conversions.To_Ada_Time_64 (Interfaces.C.long_long'Value (Text));
      return True;
   exception
      when Ada.Calendar.Time_Error | Constraint_Error =>
         return False;
   end Epoch_Time;

end Archive.Display_Text;
