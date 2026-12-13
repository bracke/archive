with Ada.Text_IO;

with Archive_Icons;

--  Draw archive's icon into the .ico and .icns committed beside it. Run from
--  the repository root after changing the drawing; tests/bin/check_all fails
--  while they differ from what it gives.
procedure Make_Icons is
begin
   Archive_Icons.Write (Archive_Icons.Windows_File, Archive_Icons.Windows_Icon ("."));
   Ada.Text_IO.Put_Line ("wrote " & Archive_Icons.Windows_File);
   Archive_Icons.Write (Archive_Icons.Mac_File, Archive_Icons.Mac_Icon ("."));
   Ada.Text_IO.Put_Line ("wrote " & Archive_Icons.Mac_File);
end Make_Icons;
